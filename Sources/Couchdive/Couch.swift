import AppKit
import CouchdiveCore

/// The conversation: listen, think, speak, act, look again.
@MainActor
final class Couch: ObservableObject {
    enum Mood: Equatable { case idle, listening, thinking, working, asking }

    @Published private(set) var mood = Mood.idle
    @Published private(set) var caption = ""
    @Published private(set) var isAwaitingApproval = false
    @Published private(set) var isLive = false
    /// It is using the person's own pointer for a moment.
    @Published private(set) var isBorrowing = false
    /// The app it works in, whatever the person switches to.
    private var target: NSRunningApplication?
    /// Paused because this app is using the microphone.
    @Published private(set) var pausedFor: String?
    private var listensAnyway = false
    /// Why it can't listen, shown until it can.
    @Published private(set) var problem: String?
    var meter: Meter { listener.meter }

    private let speaker = Speaker()
    private let listener = Listener()
    private let hands = Hands()
    private var task: Task<Void, Never>?
    private var approval: CheckedContinuation<Bool, Never>?
    private var approvalListening: Task<Void, Never>?
    private var isHolding = false
    private var heldSince = Date.distantPast
    private var log: [String] = []

    private var ears: Task<Void, Never>?
    private var pendingReply: CheckedContinuation<String, Never>?
    private var replyTimeout: Task<Void, Never>?
    private var runID = 0
    private var isRunning = false
    private var heardMore = false
    /// What it got to say to the end during this request.
    private var spoken: [String] = []
    private var wasCutOff = false
    private var lastProblem: (text: String, at: Date)?

    init() {
        hands.onEscape = { [weak self] in self?.stop() }
        hands.onBorrow = { [weak self] in self?.isBorrowing = $0 }
        listener.onPartial = { [weak self] text in
            self?.heardPartly(text)
        }
        speaker.onFinish = { [weak self] in self?.forgetOwnVoice() }
    }

    convenience init(previewCaption: String) {
        self.init()
        caption = previewCaption
    }

    // MARK: Hands-free

    /// Talking over it makes it go quiet at once.
    private func heardPartly(_ text: String) {
        let words = Echo.personWords(in: text, whileSaying: speaker.said(since: listener.startedAt))
        guard !words.isEmpty else { return }
        if speaker.isSpeaking {
            trace.notice("interrupted")
            wasCutOff = true
            speaker.stop()
        }
        caption = words
    }

    /// Starts a clean recording once its own voice has faded, unless the person is already talking.
    private func forgetOwnVoice() {
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard isLive, !isHolding, !speaker.isSpeaking,
                  Echo.personWords(in: listener.heardSoFar, whileSaying: speaker.said(since: listener.startedAt)).isEmpty else { return }
            listener.cancel()
        }
    }

    func toggleLive() {
        guard !isLive else {
            stop()
            endListening()
            Settings.keepsListening = false
            trace.notice("listening off")
            return
        }
        Settings.keepsListening = true
        startListening()
    }

    /// On from the moment the app opens, unless the person turned it off.
    func startListening() {
        guard Settings.keepsListening, !isLive else { return }
        Task {
            do {
                try await Listener.authorize()
                guard Settings.keepsListening, !isLive else { return }
                problem = nil
                isLive = true
                listener.staysOpen = true
                trace.notice("listening on")
                ears = Task { await keepListening() }
            } catch { cannotListen(error) }
        }
    }

    private func cannotListen(_ error: Error) {
        trace.error("cannot listen: \(error.localizedDescription, privacy: .public)")
        problem = error.localizedDescription
        report(error)
    }

    private func endListening() {
        ears?.cancel()
        ears = nil
        listener.staysOpen = false
        listener.cancel()
        isLive = false
        pausedFor = nil
        listensAnyway = false
        deliverReply("")
    }

    /// Lasts until the other app lets go of the microphone.
    func listenAnyway() {
        listensAnyway = true
        pausedFor = nil
    }

    /// Goes on while it talks, so the person can interrupt it.
    private func keepListening() async {
        var failures = 0
        while !Task.isCancelled {
            let other = Microphone.otherApp
            if other == nil { listensAnyway = false }
            let blocker = listensAnyway ? nil : other
            if blocker != pausedFor {
                pausedFor = blocker
                trace.notice("paused for: \(blocker ?? "nothing", privacy: .public)")
            }
            if blocker != nil || isHolding || mood == .listening && pendingReply == nil {
                try? await Task.sleep(for: .milliseconds(300))
                continue
            }
            do {
                let heard = try await listener.listenForReply(timeout: 50) { self.listensAnyway || Microphone.otherApp == nil }
                guard !Task.isCancelled else { return }
                failures = heard.isEmpty && listener.failure != nil ? failures + 1 : 0
                if failures >= 5 {
                    throw CouchError("Speech recognition isn't working: \(listener.failure ?? "unknown error") Check that Dictation is on in Keyboard settings.")
                }
                if heard.isEmpty {
                    try? await Task.sleep(for: .milliseconds(200))
                } else {
                    let own = speaker.said(since: listener.startedAt)
                    let words = Echo.personWords(in: heard, whileSaying: own)
                    if words.isEmpty { trace.notice("ignored its own voice") } else {
                        hear(words, overOwnVoice: !speaker.said(since: listener.startedAt, allowing: 0).isEmpty)
                    }
                }
            } catch is CancellationError {
                try? await Task.sleep(for: .milliseconds(150))
            } catch {
                guard !Task.isCancelled else { return }
                endListening()
                return cannotListen(error)
            }
        }
    }

    private func hear(_ words: String, overOwnVoice: Bool) {
        trace.notice("heard \(words.count) characters, running \(self.isRunning), replying \(self.pendingReply != nil)")
        if Safety.isGoodbye(words) { return toggleLive() }
        // A yes mixed with its own voice is not good enough to approve something. It asks again.
        if isAwaitingApproval, overOwnVoice, Safety.answer(words) == .yes { return deliverReply("") }
        if pendingReply != nil { return deliverReply(words) }
        if isRunning {
            if Safety.isStop(words) { return stop() }
            log.append("Person, while you worked: \(words)")
            heardMore = true
        } else if !Safety.isStop(words), Safety.isWorthAnswering(words) {
            hands.watchPerson()
            task = Task { await run(words) }
        } else {
            caption = ""
        }
    }

    private func nextReply(timeout: Double) async throws -> String {
        guard isLive else { return try await listener.listenForReply(timeout: timeout) }
        return await withCheckedContinuation { reply in
            pendingReply = reply
            replyTimeout = Task {
                try? await Task.sleep(for: .seconds(timeout))
                while listener.isHearing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
                if !Task.isCancelled { deliverReply("") }
            }
        }
    }

    private func deliverReply(_ words: String) {
        replyTimeout?.cancel()
        replyTimeout = nil
        pendingReply?.resume(returning: words)
        pendingReply = nil
    }

    // MARK: Talking to it

    /// Holding the shortcut always wins: it cuts off speech and whatever is running.
    func holdToTalk() {
        guard !isHolding else { return }
        isHolding = true
        heldSince = Date()
        stop()
        hands.watchPerson()
        Task {
            do {
                try await Listener.authorize()
                guard isHolding else { return }
                try await listener.start()
                guard isHolding else { return listener.cancel() }
                mood = .listening
                caption = "Listening…"
            } catch { report(error) }
        }
    }

    func releaseToTalk() {
        guard isHolding else { return }
        isHolding = false
        if Date().timeIntervalSince(heldSince) < 0.5 {
            listener.cancel()
            mood = .idle
            caption = ""
            return toggleLive()
        }
        guard mood == .listening else { return }
        task = Task {
            let heard = await listener.finish()
            guard !Task.isCancelled else { return }
            if heard.isEmpty {
                show("I didn't catch that.")
            } else if Safety.isStop(heard) {
                mood = .idle
                caption = ""
            } else {
                await run(heard)
            }
        }
    }

    func ask(_ request: String, in app: NSRunningApplication? = nil) {
        stop()
        hands.watchPerson()
        task = Task { await run(request, in: app) }
    }

    var isSilent = false
    /// For the self-checks.
    func finish() async { await task?.value }

    func clearCaption() { if mood == .idle { caption = "" } }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        heardMore = false
        deliverReply("")
        answerApproval(false)
        listener.cancel()
        speaker.stop()
        mood = .idle
        caption = ""
    }

    func answerApproval(_ isAllowed: Bool) {
        approvalListening?.cancel()
        approvalListening = nil
        if isAwaitingApproval { deliverReply("") }
        isAwaitingApproval = false
        approval?.resume(returning: isAllowed)
        approval = nil
    }

    // MARK: The loop

    private func run(_ request: String, in app: NSRunningApplication? = nil) async {
        runID += 1
        let id = runID
        isRunning = true
        target = app ?? NSWorkspace.shared.frontmostApplication
        defer { if id == runID { isRunning = false; hands.ghost.hide() } }
        log.append("Person: \(request)")
        spoken = []
        wasCutOff = false
        var hasWaited = false
        caption = request
        do {
            for _ in 0..<40 {
                mood = .thinking
                heardMore = false
                if target?.isTerminated == true { target = nil }
                let view = try await Eyes.look(at: target)
                target = view.app
                let step = try await Brain().next(prompt: prompt(view), jpeg: view.jpeg) { [weak self] say in
                    if !Task.isCancelled, !say.isEmpty { self?.caption = say }
                }
                try Task.checkCancellation()
                if step.status.isSpoken, !hasWaited, isPersonTalking {
                    // Never talks over them. What they say may change the answer.
                    hasWaited = true
                    await waitForPerson()
                    try Task.checkCancellation()
                    if heardMore { continue }
                }
                if !step.say.isEmpty {
                    caption = step.say
                    if step.status.isSpoken, !Echo.repeats(step.say, spoken) {
                        wasCutOff = false
                        tell(step.say)
                        await speaker.finish()
                        try Task.checkCancellation()
                        if !wasCutOff { spoken.append(step.say) }
                        log.append("You said out loud\(wasCutOff ? ", until the person cut you off" : ""): \(step.say)")
                    } else {
                        log.append("You showed on screen: \(step.say)")
                    }
                }

                switch step.status {
                case .done, .answer, .problem:
                    if heardMore { continue }
                    mood = .idle
                    if step.say.isEmpty { caption = "" }
                    return
                case .stopListening:
                    if isLive { return toggleLive() }
                    mood = .idle
                    caption = ""
                    return
                case .ask:
                    if heardMore { continue }
                    mood = .listening
                    let reply = try await nextReply(timeout: 12)
                    try Task.checkCancellation()
                    guard !reply.isEmpty else { return show(isLive ? "Tell me when you're ready." : "Hold the shortcut when you're ready.") }
                    log.append("Person: \(reply)")
                case .working:
                    mood = .working
                    do { try await act(step.actions, in: view) } catch let pause as PersonTookOver {
                        trace.notice("waiting for the person's hands")
                        caption = pause.localizedDescription
                        try await hands.waitForQuietHands()
                    }
                }
            }
            settle("This is taking too many steps, so I stopped.")
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { report(error) }
        }
    }

    private func act(_ actions: [Action], in view: Observation) async throws {
        for action in actions {
            let label = hands.label(for: action, in: view), dropLabel = hands.dropLabel(for: action, in: view)
            var what = "\(action.kind.rawValue) \(label ?? action.text ?? "")".prefix(120)
            if action.realPointer == true { what += " with the real pointer" }
            if action.kind == .drag {
                func place(_ x: Double?, _ y: Double?) -> String { x.flatMap { x in y.map { " at \(Int(x)),\(Int($0))" } } ?? "" }
                what += "\(place(action.x, action.y)) to \(dropLabel ?? "")\(place(action.toX, action.toY))"
            }
            if Safety.needsApproval(action, elementLabel: label, dropLabel: dropLabel, appBundleID: view.bundleID, windowTitle: view.windowTitle, protection: Settings.protection) {
                guard await isApproved(action, label: label, dropLabel: dropLabel, app: view.appName) else {
                    try Task.checkCancellation()
                    log.append("The person said no to: \(what). Do not try it again unless they ask.")
                    return
                }
                mood = .working
                guard hands.label(for: action, in: view) == label, hands.dropLabel(for: action, in: view) == dropLabel else {
                    log.append("Failed: \(what). The screen changed while waiting for permission.")
                    return
                }
            }
            do {
                if let opened = try await hands.perform(action, in: view) { target = opened }
                log.append("Did: \(what)")
            } catch let error as CouchError {
                log.append("Failed: \(what). \(error.localizedDescription)")
                return
            } catch let pause as PersonTookOver {
                log.append("Interrupted, maybe halfway: \(what). The person used the mouse or keyboard. Check the screen, then carry on with the task.")
                throw pause
            }
        }
    }

    /// Asks out loud, then takes a spoken yes or a click on Allow. Silence means no.
    private func isApproved(_ action: Action, label: String?, dropLabel: String?, app: String) async -> Bool {
        await speaker.finish()
        guard !Task.isCancelled else { return false }
        mood = .asking
        isAwaitingApproval = true
        tell(Self.question(action, label: label, dropLabel: dropLabel, app: app))
        return await withCheckedContinuation { decision in
            approval = decision
            approvalListening = Task {
                for attempt in 0..<2 {
                    await speaker.finish()
                    guard !Task.isCancelled else { return }
                    let reply: String
                    do { reply = try await nextReply(timeout: 10) } catch {
                        // No microphone: the buttons still work.
                        return
                    }
                    guard !Task.isCancelled else { return }
                    switch Safety.answer(reply) {
                    case .yes: return answerApproval(true)
                    case .no: return answerApproval(false)
                    case .unclear: if attempt == 0 { tell("Sorry, yes or no?") }
                    }
                }
                answerApproval(false)
            }
        }
    }

    private static func question(_ action: Action, label: String?, dropLabel: String?, app: String) -> String {
        switch action.kind {
        case .click, .doubleClick, .rightClick: return "Should I click \(label.flatMap { $0.isEmpty ? nil : $0 } ?? "this") in \(app)?"
        case .drag:
            let item = label.flatMap { $0.isEmpty ? nil : $0 } ?? "this"
            return "Should I drag \(item)\(dropLabel.flatMap { $0.isEmpty || $0 == label ? nil : " to \($0)" } ?? "") in \(app)?"
        case .type: return "Should I type \((action.text ?? "").prefix(120)) in \(app)?"
        case .key: return "Should I press \((action.text ?? "").replacingOccurrences(of: "+", with: " ")) in \(app)?"
        case .openApp, .openURL: return "Should I open \(action.text ?? "that")?"
        case .scroll, .wait: return "Should I go on?"
        }
    }

    private func prompt(_ view: Observation) -> String {
        log = Array(log.suffix(60))
        return "Log so far, oldest first:\n\(log.joined(separator: "\n"))\n\n\(view.summary)\n\nWhat is the next step?"
    }

    private func tell(_ text: String) {
        guard !text.isEmpty else { return }
        caption = text
        if !isSilent { speaker.say(text) }
    }

    /// Ends without a sound.
    private func show(_ text: String) {
        mood = .idle
        caption = text
    }

    private var isPersonTalking: Bool {
        isLive && !Echo.personWords(in: listener.heardSoFar, whileSaying: speaker.said(since: listener.startedAt)).isEmpty
    }

    private func waitForPerson() async {
        let limit = Date().addingTimeInterval(10)
        while isPersonTalking, Date() < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
    }

    private func settle(_ text: String) {
        mood = .idle
        tell(text)
    }

    private func report(_ error: Error) {
        trace.error("stopped: \(error.localizedDescription, privacy: .public)")
        let text = error.localizedDescription
        if let lastProblem, lastProblem.text == text, lastProblem.at.timeIntervalSinceNow > -300 { return show(text) }
        lastProblem = (text, Date())
        settle(text)
    }
}

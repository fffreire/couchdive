import AppKit
import CouchdiveCore

@MainActor
private final class Flag { var value = false }

/// The conversation: listen, think, speak, act, look again.
@MainActor
final class Couch: ObservableObject {
    enum Mood: Equatable { case idle, listening, thinking, working, asking }

    @Published private(set) var mood = Mood.idle
    @Published private(set) var caption = ""
    @Published private(set) var isAwaitingApproval = false
    @Published private(set) var isLive = false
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

    init() {
        hands.onEscape = { [weak self] in self?.stop() }
        listener.onPartial = { [weak self] text in
            self?.caption = text
        }
    }

    convenience init(previewCaption: String) {
        self.init()
        caption = previewCaption
    }

    // MARK: Hands-free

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

    /// The microphone is closed while it talks, so it never hears itself.
    private func keepListening() async {
        var failures = 0
        while !Task.isCancelled {
            if speaker.isSpeaking {
                await speaker.finish()
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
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
                if heard.isEmpty { try? await Task.sleep(for: .milliseconds(200)) } else { hear(heard) }
            } catch is CancellationError {
                try? await Task.sleep(for: .milliseconds(150))
            } catch {
                guard !Task.isCancelled else { return }
                endListening()
                return cannotListen(error)
            }
        }
    }

    private func hear(_ words: String) {
        trace.notice("heard \(words.count) characters, running \(self.isRunning), replying \(self.pendingReply != nil)")
        if Safety.isGoodbye(words) { return toggleLive() }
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
                try listener.start()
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
                settle("I didn't catch that.")
            } else if Safety.isStop(heard) {
                mood = .idle
                caption = ""
            } else {
                await run(heard)
            }
        }
    }

    func ask(_ request: String) {
        stop()
        hands.watchPerson()
        task = Task { await run(request) }
    }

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

    private func run(_ request: String) async {
        runID += 1
        let id = runID
        isRunning = true
        defer { if id == runID { isRunning = false } }
        log.append("Person: \(request)")
        caption = request
        do {
            for _ in 0..<40 {
                mood = .thinking
                heardMore = false
                let view = try await Eyes.look()
                let isSpoken = Flag()
                let step = try await Brain().next(prompt: prompt(view), jpeg: view.jpeg) { [weak self] say in
                    guard !Task.isCancelled else { return }
                    isSpoken.value = true
                    self?.tell(say)
                }
                try Task.checkCancellation()
                if !isSpoken.value { tell(step.say) }
                if !step.say.isEmpty { log.append("You said: \(step.say)") }

                switch step.status {
                case .done:
                    await speaker.finish()
                    try Task.checkCancellation()
                    if heardMore { continue }
                    mood = .idle
                    if step.say.isEmpty { caption = "" }
                    return
                case .ask:
                    await speaker.finish()
                    try Task.checkCancellation()
                    if heardMore { continue }
                    mood = .listening
                    let reply = try await nextReply(timeout: 12)
                    try Task.checkCancellation()
                    guard !reply.isEmpty else { return settle(isLive ? "No rush. Tell me when you're ready." : "No rush. Hold the shortcut when you're ready.") }
                    log.append("Person: \(reply)")
                case .working:
                    mood = .working
                    try await act(step.actions, in: view)
                }
            }
            settle("This is taking too many steps, so I stopped. Want to try it another way?")
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { report(error) }
        }
    }

    private func act(_ actions: [Action], in view: Observation) async throws {
        for action in actions {
            let label = hands.label(for: action, in: view)
            let what = "\(action.kind.rawValue) \(label ?? action.text ?? "")".prefix(120)
            if Safety.needsApproval(action, elementLabel: label, appBundleID: view.bundleID) {
                guard await isApproved(action, label: label, app: view.appName) else {
                    try Task.checkCancellation()
                    log.append("The person said no to: \(what). Do not try it again unless they ask.")
                    return
                }
                mood = .working
                guard hands.label(for: action, in: view) == label else {
                    log.append("Failed: \(what). The screen changed while waiting for permission.")
                    return
                }
            }
            do {
                try await hands.perform(action, in: view)
                log.append("Did: \(what)")
            } catch let error as CouchError {
                log.append("Failed: \(what). \(error.localizedDescription)")
                return
            }
        }
    }

    /// Asks out loud, then takes a spoken yes or a click on Allow. Silence means no.
    private func isApproved(_ action: Action, label: String?, app: String) async -> Bool {
        await speaker.finish()
        guard !Task.isCancelled else { return false }
        mood = .asking
        isAwaitingApproval = true
        tell(Self.question(action, label: label, app: app))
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

    private static func question(_ action: Action, label: String?, app: String) -> String {
        switch action.kind {
        case .click, .doubleClick, .rightClick: return "Should I click \(label.flatMap { $0.isEmpty ? nil : $0 } ?? "this") in \(app)?"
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
        if isLive {
            // Whatever the person was halfway through saying still counts.
            let cutOff = listener.interrupt()
            if !cutOff.isEmpty, isRunning, pendingReply == nil {
                hear(cutOff)
                guard isRunning else { return }
            }
        }
        caption = text
        speaker.say(text)
    }

    private func settle(_ text: String) {
        mood = .idle
        tell(text)
    }

    private func report(_ error: Error) {
        trace.error("stopped: \(error.localizedDescription, privacy: .public)")
        settle(error.localizedDescription)
    }
}

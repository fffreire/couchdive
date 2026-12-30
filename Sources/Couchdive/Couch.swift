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

    private let speaker = Speaker()
    private let listener = Listener()
    private let hands = Hands()
    private var task: Task<Void, Never>?
    private var approval: CheckedContinuation<Bool, Never>?
    private var approvalListening: Task<Void, Never>?
    private var isHolding = false
    private var log: [String] = []

    init() {
        hands.onEscape = { [weak self] in self?.stop() }
        listener.onPartial = { [weak self] in self?.caption = $0 }
    }

    // MARK: Talking to it

    /// Holding the shortcut always wins: it cuts off speech and whatever is running.
    func holdToTalk() {
        guard !isHolding else { return }
        isHolding = true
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
        guard mood == .listening else { return }
        mood = .thinking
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

    func stop() {
        task?.cancel()
        task = nil
        answerApproval(false)
        listener.cancel()
        speaker.stop()
        mood = .idle
        caption = ""
    }

    func answerApproval(_ isAllowed: Bool) {
        approvalListening?.cancel()
        approvalListening = nil
        isAwaitingApproval = false
        approval?.resume(returning: isAllowed)
        approval = nil
    }

    // MARK: The loop

    private func run(_ request: String) async {
        log.append("Person: \(request)")
        do {
            for _ in 0..<40 {
                mood = .thinking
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
                    if !Task.isCancelled { mood = .idle }
                    return
                case .ask:
                    await speaker.finish()
                    try Task.checkCancellation()
                    mood = .listening
                    let reply = try await listener.listenForReply(timeout: 12)
                    guard !reply.isEmpty else { return settle("No rush. Hold the shortcut when you're ready.") }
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
                    do { reply = try await listener.listenForReply(timeout: 10) } catch {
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
        caption = text
        speaker.say(text)
    }

    private func settle(_ text: String) {
        mood = .idle
        tell(text)
    }

    private func report(_ error: Error) { settle(error.localizedDescription) }
}

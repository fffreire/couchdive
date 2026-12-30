import AVFoundation
import NaturalLanguage

/// Says things out loud with the best voice installed for the language of the text.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var pending: Set<ObjectIdentifier> = []
    private var said: [String] = []
    private var saidUntil = Date.distantPast
    /// It got to the end without being interrupted.
    var onFinish: () -> Void = {}

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool { !pending.isEmpty }

    /// What may still be in a recording that started at this moment.
    func said(since start: Date) -> String {
        isSpeaking || saidUntil > start ? said.joined(separator: " ") : ""
    }

    func say(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(Settings.speechRate)
        if !isSpeaking { said = [] }
        said.append(text)
        pending.insert(ObjectIdentifier(utterance))
        synthesizer.speak(utterance)
    }

    func stop() {
        if isSpeaking { saidUntil = Date() }
        synthesizer.stopSpeaking(at: .immediate)
        pending = []
        resumeWaiting()
    }

    func finish() async {
        guard !pending.isEmpty else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            if pending.remove(id) != nil, pending.isEmpty {
                saidUntil = Date()
                onFinish()
                resumeWaiting()
            }
        }
    }

    private func resumeWaiting() {
        let resumed = waiting
        waiting = []
        resumed.forEach { $0.resume() }
    }

    private static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        let chosen = AVSpeechSynthesisVoice(identifier: Settings.voiceID)
        let home = chosen?.language ?? Settings.listeningLocale.identifier(.bcp47)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guess = recognizer.languageHypotheses(withMaximum: 1).first
        let isSure = text.count > 20 && (guess?.value ?? 0) > 0.8
        let language = isSure ? guess?.key.rawValue ?? home : home
        if let chosen, chosen.language.prefix(2) == language.prefix(2) { return chosen }
        return bestVoice(language: language, preferring: Settings.listeningLocale.identifier(.bcp47))
    }

    static func bestVoice(language: String, preferring region: String) -> AVSpeechSynthesisVoice? {
        let fallback = AVSpeechSynthesisVoice(language: language.prefix(2) == region.prefix(2) ? region : language)
        let better = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.prefix(2) == language.prefix(2) && $0.quality != .default }
            .max { ($0.quality.rawValue, $0.language == region ? 1 : 0) < ($1.quality.rawValue, $1.language == region ? 1 : 0) }
        return better ?? fallback
    }
}

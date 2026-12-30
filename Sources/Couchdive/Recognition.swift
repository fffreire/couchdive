import AVFoundation
import Speech

/// Turns one stretch of speech into text, on this Mac.
protocol Recognition: AnyObject, Sendable {
    func hear(_ buffer: AVAudioPCMBuffer)
    func endAudio()
    func cancel()
}

/// The text so far, whether that was the last of it, and what went wrong if anything did.
typealias OnText = @Sendable (_ text: String?, _ ended: Bool, _ failure: String?) -> Void

/// For Macs without the newer recogniser.
final class OlderRecognition: Recognition, @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?

    init(locale: Locale, onText: @escaping OnText) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw CouchError("This Mac can't recognise \(locale.identifier) offline yet. Turn on Dictation for that language in Keyboard settings.")
        }
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        task = recognizer.recognitionTask(with: request) { result, error in
            let isSilence = (error as NSError?)?.code == 1110
            onText(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true, isSilence ? nil : error?.localizedDescription)
        }
    }

    func hear(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
    func endAudio() { request.endAudio() }
    func cancel() { task?.cancel() }
}

// The runners that test this may still have an SDK without it.
#if compiler(>=6.2)
@available(macOS 26, *)
final class NewerRecognition: Recognition, @unchecked Sendable {
    private let audio: AsyncStream<AVAudioPCMBuffer>.Continuation
    private var task: Task<Void, Never>?

    /// The closest language it knows, downloaded from Apple if needed. nil when there is none.
    static func locale(for wanted: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else { return nil }
        do {
            try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)])?.downloadAndInstall()
            return locale
        } catch { return nil }
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
    }

    init(locale: Locale, onText: @escaping OnText) {
        let (stream, audio) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        self.audio = audio
        task = Task {
            let transcriber = Self.transcriber(locale)
            let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
            let reader = Task {
                var settled = ""
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    onText((settled + text).trimmingCharacters(in: .whitespaces), false, nil)
                    if result.isFinal { settled += text }
                }
            }
            do {
                if let end = try await analyzer.analyzeSequence(stream.map { AnalyzerInput(buffer: $0) }), !Task.isCancelled {
                    try await analyzer.finalizeAndFinish(through: end)
                    try await reader.value
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                onText(nil, true, nil)
            } catch {
                await analyzer.cancelAndFinishNow()
                onText(nil, true, Task.isCancelled ? nil : error.localizedDescription)
            }
            reader.cancel()
        }
    }

    func hear(_ buffer: AVAudioPCMBuffer) { audio.yield(buffer) }
    func endAudio() { audio.finish() }
    func cancel() {
        audio.finish()
        task?.cancel()
    }
}
#endif

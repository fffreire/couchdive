import AVFoundation
import Speech

/// How loud the microphone is right now, 0 to 1.
@MainActor
final class Meter: ObservableObject {
    @Published var level = 0.0
}

/// Microphone to text, on this Mac only. Audio is never saved or sent anywhere.
@MainActor
final class Listener {
    private var engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var transcript = ""
    private var lastChange = Date()
    private var isFinal = false
    private var session = 0
    /// Why recognition last ended without hearing anything, other than silence.
    private(set) var failure: String?
    var onPartial: (String) -> Void = { _ in }
    let meter = Meter()

    static func authorize() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw CouchError("I can't hear you. Turn on Microphone for Couchdive in System Settings.")
        }
        let status = await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw CouchError("Turn on Speech Recognition for Couchdive in System Settings.")
        }
    }

    func start() throws {
        cancel()
        let locale = Settings.listeningLocale
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw CouchError("This Mac can't recognise \(locale.identifier) offline yet. Turn on Dictation for that language in Keyboard settings.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        self.request = request
        transcript = ""
        isFinal = false
        failure = nil
        lastChange = Date()
        session += 1
        let current = session

        // A fresh engine each time: an old one crashes after the headphones change.
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CouchError("I can't find a microphone.") }
        Self.tap(input, format: format, into: request) { [meter] level in
            Task { @MainActor in meter.level = level }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            cancel()
            throw CouchError("The microphone didn't start: \(error.localizedDescription)")
        }
        recognition = recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || result?.isFinal == true
            let isSilence = (error as NSError?)?.code == 1110
            let failure = isSilence ? nil : error?.localizedDescription
            Task { @MainActor [weak self] in self?.receive(text, ended: ended, failure: failure, session: current) }
        }
    }

    /// Stops the microphone and waits briefly for the last words.
    func finish() async -> String {
        guard request != nil else { return "" }
        let current = session
        stopMicrophone()
        request?.endAudio()
        let deadline = Date().addingTimeInterval(1.5)
        while !isFinal, session == current, Date() < deadline { try? await Task.sleep(for: .milliseconds(30)) }
        // A newer recording may have started while this one was wrapping up.
        guard session == current else { return "" }
        let heard = transcript
        cancel()
        return heard
    }

    var isHearing: Bool { request != nil && !transcript.isEmpty }

    /// Closes the microphone at once and returns what was heard so far.
    func interrupt() -> String {
        let heard = request == nil ? "" : transcript
        cancel()
        return heard
    }

    /// Listens until the person stops talking, or says nothing at all. Drops everything if it may no longer listen.
    func listenForReply(timeout: Double, while isAllowed: () -> Bool = { true }) async throws -> String {
        try start()
        let current = session
        let started = Date()
        while !Task.isCancelled, session == current, !isFinal {
            guard isAllowed() else {
                cancel()
                throw CancellationError()
            }
            try? await Task.sleep(for: .milliseconds(80))
            if transcript.isEmpty ? Date().timeIntervalSince(started) > timeout : Date().timeIntervalSince(lastChange) > 1.3 { break }
        }
        if Task.isCancelled || session != current {
            if session == current { cancel() }
            throw CancellationError()
        }
        return await finish()
    }

    func cancel() {
        session += 1
        stopMicrophone()
        recognition?.cancel()
        recognition = nil
        request = nil
    }

    private func receive(_ text: String?, ended: Bool, failure: String?, session: Int) {
        guard session == self.session else { return }
        if let text, !text.isEmpty, text != transcript {
            transcript = text
            lastChange = Date()
            onPartial(text)
        }
        if ended {
            isFinal = true
            self.failure = failure
        }
    }

    private func stopMicrophone() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        meter.level = 0
    }

    /// The tap runs on the audio thread, so it must not belong to the main actor.
    private nonisolated static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, into request: SFSpeechAudioBufferRecognitionRequest,
                                       onLevel: @escaping @Sendable (Double) -> Void) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let power = (0..<Int(buffer.frameLength)).reduce(Float(0)) { $0 + samples[$1] * samples[$1] } / Float(buffer.frameLength)
            // -55 dB is a quiet room, -15 dB is talking close to the Mac.
            onLevel(min(1, max(0, (10 * log10(Double(power) + 1e-9) + 55) / 40)))
        }
    }
}

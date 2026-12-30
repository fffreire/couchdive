@preconcurrency import AVFoundation
import Speech

/// How loud the microphone is right now, 0 to 1.
@MainActor
final class Meter: ObservableObject {
    @Published var level = 0.0
}

/// Passes the microphone on. Between two recordings it keeps the sound, so no first word gets lost.
private final class AudioFeed: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let lock = NSLock()
    private var recognition: Recognition?
    private var waiting: [AVAudioPCMBuffer] = []

    func push(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            if let recognition { return recognition.hear(buffer) }
            waiting = waiting.suffix(100) + [buffer]
        }
    }

    func connect(_ recognition: Recognition?) {
        lock.withLock {
            self.recognition = recognition
            if let recognition { waiting.forEach(recognition.hear) }
            waiting = []
        }
    }
}

/// Microphone to text, on this Mac only. Audio is never saved or sent anywhere.
@MainActor
final class Listener {
    private var engine: AVAudioEngine?
    private var engineChanges: NSObjectProtocol?
    private let feed = AudioFeed()
    private var recognition: Recognition?
    private var newerLocale: (wanted: Locale, found: Locale?)?
    private var transcript = ""
    private var lastChange = Date()
    private var isFinal = false
    private var session = 0
    /// Keeps the microphone open between one sentence and the next.
    var staysOpen = false { didSet { if !staysOpen, recognition == nil { closeMicrophone() } } }
    /// Why recognition last ended without hearing anything, other than silence.
    private(set) var failure: String?
    private(set) var startedAt = Date()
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

    func start() async throws {
        cancel()
        let current = session
        let recognition = try await makeRecognition(session: current + 1)
        guard session == current else {
            recognition.cancel()
            throw CancellationError()
        }
        session += 1
        transcript = ""
        isFinal = false
        failure = nil
        lastChange = Date()
        startedAt = Date()
        self.recognition = recognition
        do { try openMicrophone() } catch {
            cancel()
            throw error
        }
        feed.connect(recognition)
    }

    private func makeRecognition(session: Int) async throws -> Recognition {
        let wanted = Settings.listeningLocale
        let onText: OnText = { text, ended, failure in
            Task { @MainActor [weak self] in self?.receive(text, ended: ended, failure: failure, session: session) }
        }
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            if newerLocale?.wanted != wanted { newerLocale = (wanted, await NewerRecognition.locale(for: wanted)) }
            if let locale = newerLocale?.found { return NewerRecognition(locale: locale, onText: onText) }
        }
        #endif
        return try OlderRecognition(locale: wanted, onText: onText)
    }

    /// Waits briefly for the last words.
    func finish() async -> String {
        guard recognition != nil else { return "" }
        let current = session
        feed.connect(nil)
        recognition?.endAudio()
        if !staysOpen { closeMicrophone() }
        let deadline = Date().addingTimeInterval(1.5)
        while !isFinal, session == current, Date() < deadline { try? await Task.sleep(for: .milliseconds(30)) }
        // A newer recording may have started while this one was wrapping up.
        guard session == current else { return "" }
        let heard = transcript
        // Not cancel(): what was said since then belongs to the next recording.
        session += 1
        recognition?.cancel()
        recognition = nil
        return heard
    }

    var isHearing: Bool { recognition != nil && !transcript.isEmpty }
    var heardSoFar: String { recognition == nil ? "" : transcript }

    /// Listens until the person stops talking, or says nothing at all. Drops everything if it may no longer listen.
    func listenForReply(timeout: Double, while isAllowed: () -> Bool = { true }) async throws -> String {
        try await start()
        let current = session
        while !Task.isCancelled, session == current, !isFinal {
            guard isAllowed() else {
                cancel()
                closeMicrophone()
                throw CancellationError()
            }
            try? await Task.sleep(for: .milliseconds(80))
            // Long enough to search for a word in a second language.
            if transcript.isEmpty ? Date().timeIntervalSince(startedAt) > timeout : Date().timeIntervalSince(lastChange) > 1.6 { break }
        }
        if Task.isCancelled || session != current {
            if session == current { cancel() }
            throw CancellationError()
        }
        return await finish()
    }

    func cancel() {
        session += 1
        feed.connect(nil)
        recognition?.cancel()
        recognition = nil
        if !staysOpen { closeMicrophone() }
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
            if let failure {
                trace.error("recognition failed: \(failure, privacy: .public)")
                // Try the older one next time.
                newerLocale?.found = nil
            }
        }
    }

    // MARK: Microphone

    private func openMicrophone() throws {
        guard engine == nil else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let converter = AVAudioConverter(from: format, to: AudioFeed.format) else {
            throw CouchError("I can't find a microphone.")
        }
        Self.tap(input, format: format, converter: converter, into: feed) { [meter] level in
            Task { @MainActor in meter.level = level }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CouchError("The microphone didn't start: \(error.localizedDescription)")
        }
        self.engine = engine
        // Other headphones, another microphone: this engine is done, and the next recording opens a new one.
        engineChanges = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closeMicrophone()
                self?.isFinal = true
            }
        }
    }

    private func closeMicrophone() {
        guard let engine else { return }
        if let engineChanges { NotificationCenter.default.removeObserver(engineChanges) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        meter.level = 0
    }

    /// The tap runs on the audio thread, so it must not belong to the main actor.
    private nonisolated static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, converter: AVAudioConverter, into feed: AudioFeed,
                                       onLevel: @escaping @Sendable (Double) -> Void) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            if let converted = convert(buffer, with: converter) { feed.push(converted) }
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let power = (0..<Int(buffer.frameLength)).reduce(Float(0)) { $0 + samples[$1] * samples[$1] } / Float(buffer.frameLength)
            // -55 dB is a quiet room, -15 dB is talking close to the Mac.
            onLevel(min(1, max(0, (10 * log10(Double(power) + 1e-9) + 55) / 40)))
        }
    }

    private nonisolated static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let frames = Double(buffer.frameLength) * AudioFeed.format.sampleRate / buffer.format.sampleRate
        guard let output = AVAudioPCMBuffer(pcmFormat: AudioFeed.format, frameCapacity: AVAudioFrameCount(frames) + 32) else { return nil }
        var isUsed = false
        converter.convert(to: output, error: nil) { _, status in
            status.pointee = isUsed ? .noDataNow : .haveData
            defer { isUsed = true }
            return isUsed ? nil : buffer
        }
        return output.frameLength > 0 ? output : nil
    }

    /// Plays a sound file into the recogniser at normal speed, as if it came from the microphone.
    func transcribe(file: URL) async throws -> String {
        let recognition = try await makeRecognition(session: session)
        self.recognition = recognition
        transcript = ""
        isFinal = false
        let file = try AVAudioFile(forReading: file)
        guard let converter = AVAudioConverter(from: file.processingFormat, to: AudioFeed.format) else { throw CouchError("I can't read that file.") }
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else { break }
            try file.read(into: buffer, frameCount: 1024)
            if let converted = Self.convert(buffer, with: converter) { recognition.hear(converted) }
            try await Task.sleep(for: .seconds(1024 / file.processingFormat.sampleRate))
        }
        return await finish()
    }
}

import AVFoundation
import CouchdiveCore
import Speech
import SwiftUI

@MainActor
final class BarSide: ObservableObject {
    /// nil is the normal, horizontal bar.
    @Published var edge = ScreenEdge(rawValue: UserDefaults.standard.string(forKey: "barEdge") ?? "") {
        didSet { UserDefaults.standard.set(edge?.rawValue, forKey: "barEdge") }
    }

    init() {}
    /// For pictures: setting it here doesn't save it.
    init(preview: ScreenEdge?) { edge = preview }
}

/// Always on screen while the app is open: whether it's listening, what it heard and what it's doing.
/// On the side of the screen it becomes a narrow strip, and words appear next to it only when there are any.
struct BarView: View {
    @ObservedObject var couch: Couch
    @ObservedObject var side: BarSide
    let onSettings: () -> Void

    var body: some View {
        Group {
            switch side.edge {
            case nil: horizontal
            case .left?: HStack(spacing: 8) { strip; bubble }
            case .right?: HStack(spacing: 8) { bubble; strip }
            }
        }
        .buttonStyle(.plain)
    }

    private var horizontal: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                microphone
                words.frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).overlay(DragHandle())
                if isPaused, couch.caption.isEmpty {
                    Button("Listen anyway", action: couch.listenAnyway).font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
                        .help(listenAnywayHelp)
                }
                stopButton
                settingsButton
            }
            approval
        }
        .padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 8)
        .frame(width: 380)
        .modifier(BarBackground())
    }

    private var strip: some View {
        VStack(spacing: 8) {
            microphone.help(couch.caption.isEmpty ? text : "")
            if isPaused {
                Button(action: couch.listenAnyway) { Image(systemName: "phone.badge.waveform").foregroundStyle(.orange).frame(width: 26, height: 26) }
                    .help("\(text). Click to listen anyway. \(listenAnywayHelp).").accessibilityLabel("Listen anyway")
            }
            stopButton
            settingsButton
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).frame(width: 34, height: 18).overlay(DragHandle()).help("Drag to move")
        }
        .padding(8)
        .modifier(BarBackground())
    }

    @ViewBuilder private var bubble: some View {
        if !couch.caption.isEmpty || couch.isAwaitingApproval {
            VStack(alignment: .leading, spacing: 10) { words; approval }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(width: 280, alignment: .leading)
                .modifier(BarBackground())
        }
    }

    private var microphone: some View {
        Button(action: couch.toggleLive) {
            Group {
                if couch.isLive && !isPaused { Waveform(meter: couch.meter) } else { Image(systemName: "mic.slash.fill").foregroundStyle(.secondary) }
            }
            .frame(width: 34, height: 34)
            .background(couch.isLive ? AnyShapeStyle(.orange.opacity(0.2)) : AnyShapeStyle(.quaternary), in: Circle())
        }
        .help(couch.isLive ? "Stop listening" : "Start listening")
        .accessibilityLabel(couch.isLive ? "Stop listening" : "Start listening")
    }

    private var words: some View {
        Text(text).font(.system(size: 14, weight: .medium)).lineLimit(4)
            .foregroundStyle(couch.caption.isEmpty ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var stopButton: some View {
        if couch.mood == .thinking || couch.mood == .working {
            Button(action: couch.stop) { Image(systemName: "stop.fill").frame(width: 26, height: 26) }
                .help("Stop what it's doing").accessibilityLabel("Stop what it's doing")
        }
    }

    private var settingsButton: some View {
        Button(action: onSettings) { Image(systemName: "gearshape").foregroundStyle(.secondary).frame(width: 26, height: 26) }
            .help("Settings").accessibilityLabel("Settings")
    }

    @ViewBuilder private var approval: some View {
        if couch.isAwaitingApproval {
            HStack {
                Button("No") { couch.answerApproval(false) }.buttonStyle(.bordered)
                Button("Allow") { couch.answerApproval(true) }.buttonStyle(.borderedProminent).tint(.orange)
                Text("or say yes or no").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var isPaused: Bool { couch.pausedFor != nil }
    private let listenAnywayHelp = "It will hear the call too, and people on it may hear it talk"

    private var text: String {
        if !couch.caption.isEmpty { return couch.caption }
        if couch.mood == .thinking { return "Thinking…" }
        if let app = couch.pausedFor { return "Paused: \(app) is using the mic" }
        if couch.isLive { return "Listening. Just talk." }
        return couch.problem ?? "Not listening. Click the mic to start."
    }
}

private struct BarBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(DragHandle())
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 25))
            .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(.primary.opacity(0.1)))
    }
}

/// Drags the bar. SwiftUI swallows the clicks that would normally move a window.
struct DragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

/// Moves with your voice, so you can see that it hears you.
struct Waveform: View {
    @ObservedObject var meter: Meter
    private let shape = [0.45, 0.8, 1, 0.7, 0.4]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(shape.indices, id: \.self) { i in
                Capsule().fill(.orange).frame(width: 3, height: 4 + 16 * shape[i] * meter.level)
            }
        }
        .animation(.easeOut(duration: 0.1), value: meter.level)
    }
}

struct AskView: View {
    @State private var text = ""
    let onAsk: (String) -> Void

    var body: some View {
        TextField("What should I do from the couch?", text: $text)
            .textFieldStyle(.plain).font(.system(size: 18)).padding(18).frame(width: 480)
            .onSubmit {
                let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
                text = ""
                if !request.isEmpty { onAsk(request) }
            }
    }
}

struct SettingsView: View {
    @ObservedObject var keys: ShortcutKeys
    var height: CGFloat = 660
    @AppStorage("brain") private var brain = Settings.BrainKind.claudeCode
    @AppStorage("model") private var model = Settings.models[0].0
    @AppStorage("voiceID") private var voiceID = ""
    @AppStorage("speechRate") private var speechRate = 1.05
    @AppStorage("listeningLocale") private var listeningLocale = ""
    @AppStorage("protection") private var protection = Settings.protection
    @State private var key = ""
    @State private var keyMessage = Keychain.read() == nil ? "" : "A key is saved in your Keychain."
    @State private var permissions = Permissions()
    let onTestVoice: () -> Void

    private let refresh = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    private let voices = AVSpeechSynthesisVoice.speechVoices().sorted { ($0.language, -$0.quality.rawValue, $0.name) < ($1.language, -$1.quality.rawValue, $1.name) }
    private let locales = SFSpeechRecognizer.supportedLocales().sorted { $0.identifier < $1.identifier }

    var body: some View {
        Form {
            Section("Permissions") {
                permission("Accessibility", "to use the mouse and keyboard", permissions.accessibility) {
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                }
                permission("Screen Recording", "to see what's on screen", permissions.screen) { CGRequestScreenCaptureAccess() }
                permission("Microphone and speech", "to hear you", permissions.voice) { Task { try? await Listener.authorize() } }
            }
            Section("Shortcut") {
                HStack {
                    Text("Listening on or off")
                    Spacer()
                    if keys.shortcut != .standard, !keys.isRecording { Button("Use \(Shortcut.standard.label)", action: keys.useStandard).buttonStyle(.link) }
                    Button(keys.isRecording ? "Press the keys…" : keys.shortcut.label) { keys.isRecording ? keys.cancelRecording() : keys.record() }
                        .help(keys.isRecording ? "Esc cancels" : "Click to change it").accessibilityLabel("Shortcut: \(keys.shortcut.label). Click to change it.")
                }
                if let problem = keys.problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                Text("Tap it to turn listening on or off, or hold it while you talk. To change it, click it and press two keys together, or one key with ⌃, ⌥ or ⌘.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Brain") {
                Picker("Use", selection: $brain) {
                    Text("My Claude Code login").tag(Settings.BrainKind.claudeCode)
                    Text("An Anthropic API key").tag(Settings.BrainKind.apiKey)
                }
                Picker("Model", selection: $model) { ForEach(Settings.models, id: \.0) { Text($0.1).tag($0.0) } }
                if brain == .apiKey {
                    SecureField("API key", text: $key).onSubmit(saveKey)
                    HStack { Button("Save key", action: saveKey); Text(keyMessage).font(.caption).foregroundStyle(.secondary) }
                }
                Text("Audio stays on this Mac. What you say goes to Claude as text, with a screenshot for each step. While it listens, that includes anything it hears nearby.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Voice") {
                Picker("Speaks with", selection: $voiceID) {
                    Text("Best installed voice").tag("")
                    ForEach(voices, id: \.identifier) { Text("\($0.name) · \($0.language)").tag($0.identifier) }
                }
                Picker("Listens for", selection: $listeningLocale) {
                    Text("System language").tag("")
                    ForEach(locales, id: \.identifier) { locale in
                        Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                    }
                }
                Slider(value: $speechRate, in: 0.8...1.3) { Text("Speed") }
                HStack {
                    Button("Hear it", action: onTestVoice)
                    Text("Nicer voices: System Settings, Accessibility, Spoken Content, System voice, Manage Voices.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Before it acts") {
                Picker("Protection", selection: $protection) {
                    Text("Low").tag(Protection.low)
                    Text("Medium").tag(Protection.medium)
                    Text("High").tag(Protection.high)
                }.pickerStyle(.segmented)
                Text(protectionMeaning)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("It listens while the bar shows a waveform. Click the waveform, tap \(keys.shortcut.label) or say \"stop listening\" to turn it off. It speaks only when it needs you or has your answer, and goes quiet if you talk. It has its own orange pointer, so you can keep using yours. Now and then it borrows yours for a moment, and waits if you're busy. Esc stops it.")
            }
        }
        .formStyle(.grouped).frame(width: 500, height: height)
        .onReceive(refresh) { _ in permissions = Permissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in keys.cancelRecording() }
    }

    private var protectionMeaning: String {
        switch protection {
        case .low: "Never asks for a yes, not even to pay, merge or delete. If it gets something wrong, nothing stops it except you."
        case .medium: "Does what you ask, including sending and deleting. Asks first for payments, ads, GitHub pull requests, and anything risky you didn't ask for."
        case .high: "Asks once before the step that counts, such as sending, deleting or paying. Opening things and typing need no yes."
        }
    }

    private func permission(_ name: String, _ why: String, _ isOn: Bool, request: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle").foregroundStyle(isOn ? .green : .secondary)
            Text(name)
            Text(why).foregroundStyle(.secondary)
            Spacer()
            if !isOn { Button("Turn on", action: request) }
        }
    }

    private func saveKey() {
        do {
            try Keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
            keyMessage = key.isEmpty ? "Key removed." : "Saved in your Keychain."
            key = ""
        } catch { keyMessage = error.localizedDescription }
    }
}

struct Permissions {
    let accessibility = AXIsProcessTrusted()
    let screen = CGPreflightScreenCaptureAccess()
    let voice = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && SFSpeechRecognizer.authorizationStatus() == .authorized
}

import AVFoundation
import Speech
import SwiftUI

/// What it is doing and saying, at the bottom of the screen.
struct CaptionView: View {
    @ObservedObject var couch: Couch

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.orange).symbolEffect(.pulse, isActive: couch.mood != .idle)
                Text(couch.caption.isEmpty ? "Thinking…" : couch.caption)
                    .font(.system(size: 15, weight: .medium)).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            if couch.isAwaitingApproval {
                HStack {
                    Button("No") { couch.answerApproval(false) }
                    Button("Allow") { couch.answerApproval(true) }.buttonStyle(.borderedProminent).tint(.orange)
                    Text("or say yes or no").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .frame(width: 560, height: 170, alignment: .bottom)
    }

    private var symbol: String {
        switch couch.mood {
        case .idle: return "sofa.fill"
        case .listening: return "waveform"
        case .thinking: return "ellipsis"
        case .working: return "cursorarrow.motionlines"
        case .asking: return "hand.raised.fill"
        }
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
    @AppStorage("brain") private var brain = Settings.BrainKind.claudeCode
    @AppStorage("model") private var model = Settings.models[0].0
    @AppStorage("voiceID") private var voiceID = ""
    @AppStorage("speechRate") private var speechRate = 1.05
    @AppStorage("listeningLocale") private var listeningLocale = ""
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
                Text("Audio stays on this Mac. What you say goes to Claude as text, with a screenshot for each step. With Keep listening on, that includes anything it hears nearby.")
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
            Section {
                Text("Tap ⌃⌥Space and it keeps listening until you tap again or say \"stop listening\". Or hold it to talk once. Esc or grabbing the mouse stops what it's doing.")
            }
        }
        .formStyle(.grouped).frame(width: 500, height: 660)
        .onReceive(refresh) { _ in permissions = Permissions() }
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

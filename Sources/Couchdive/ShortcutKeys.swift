import AppKit
import CouchdiveCore

/// The shortcut in use: keeps it working, and records a new one in Settings.
@MainActor
final class ShortcutKeys: ObservableObject {
    @Published private(set) var shortcut = Settings.shortcut
    @Published private(set) var isRecording = false
    @Published private(set) var problem: String?
    private var hotKey: HotKey?
    private var chord: ChordTap?
    private var retry: Timer?
    private var monitor: Any?
    private var pressed: [Shortcut.Key] = []
    private let onPress: () -> Void
    private let onRelease: () -> Void

    init(onPress: @escaping () -> Void = {}, onRelease: @escaping () -> Void = {}) {
        self.onPress = onPress
        self.onRelease = onRelease
    }

    func start() {
        stop()
        if shortcut.isChord {
            chord = ChordTap(keys: Set(shortcut.keys.map(\.code)), onPress: onPress, onRelease: onRelease)
            // Works as soon as Accessibility is turned on, without reopening the app.
            if chord == nil {
                retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.start() }
                }
            }
        } else {
            hotKey = HotKey(shortcut, onPress: onPress, onRelease: onRelease)
            if hotKey == nil { problem = "Another app is using \(shortcut.label). Pick something else." }
        }
    }

    func stop() {
        retry?.invalidate()
        chord?.stop()
        hotKey?.stop()
        chord = nil
        hotKey = nil
    }

    // MARK: Picking another one

    func record() {
        guard monitor == nil else { return }
        stop()
        problem = nil
        pressed = []
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.recorded(event) }
            return nil
        }
    }

    func cancelRecording() {
        guard isRecording else { return }
        finish(with: nil)
    }

    func useStandard() {
        guard !isRecording else { return }
        problem = nil
        save(.standard)
        start()
    }

    private func recorded(_ event: NSEvent) {
        guard isRecording, !(event.type == .keyDown && event.isARepeat) else { return }
        if event.type == .keyUp {
            // One key went down and came up alone.
            if pressed.contains(where: { $0.code == event.keyCode }) { finish(with: Shortcut(keys: pressed)) }
            return
        }
        let modifiers = Self.modifiers(event.modifierFlags)
        if event.keyCode == 53, modifiers.isEmpty { return cancelRecording() }
        pressed.append(Shortcut.Key(code: event.keyCode, name: Self.name(of: event)))
        let shortcut = Shortcut(keys: pressed, modifiers: modifiers)
        // A plain first key may still get a second one.
        if shortcut.problem == nil || pressed.count == 2 || !modifiers.isEmpty { finish(with: shortcut) }
    }

    private func finish(with new: Shortcut?) {
        isRecording = false
        if let new {
            problem = new.problem
            if new.problem == nil { save(new) }
        }
        let keys = pressed
        Task {
            // Wait for the fingers to come off, or the keys would press buttons in Settings.
            while keys.contains(where: { CGEventSource.keyState(.combinedSessionState, key: $0.code) }) { try? await Task.sleep(for: .milliseconds(30)) }
            try? await Task.sleep(for: .milliseconds(50))
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            start()
        }
    }

    private func save(_ new: Shortcut) {
        shortcut = new
        Settings.shortcut = new
    }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> Set<KeyCombo.Modifier> {
        let all: [(NSEvent.ModifierFlags, KeyCombo.Modifier)] = [(.command, .command), (.shift, .shift), (.option, .option), (.control, .control)]
        return Set(all.filter { flags.contains($0.0) }.map(\.1))
    }

    private static func name(of event: NSEvent) -> String {
        let names: [UInt16: String] = [
            49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 53: "Esc", 76: "Enter", 117: "Forward Delete", 123: "←", 124: "→", 125: "↓", 126: "↑",
            115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
            100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        ]
        if let name = names[event.keyCode] { return name }
        let typed = event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        return typed.isEmpty ? "Key \(event.keyCode)" : typed
    }
}

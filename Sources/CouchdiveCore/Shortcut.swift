import Foundation

/// The keys that turn listening on and off: two plain keys pressed together, or one key with ⌃, ⌥ or ⌘.
public struct Shortcut: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Sendable {
        public let code: UInt16
        public let name: String
        public init(code: UInt16, name: String) { self.code = code; self.name = name }
    }

    public let keys: [Key]
    public let modifiers: Set<KeyCombo.Modifier>

    public init(keys: [Key], modifiers: Set<KeyCombo.Modifier> = []) {
        self.keys = keys
        self.modifiers = modifiers
    }

    public static let standard = Shortcut(keys: [Key(code: 49, name: "Space"), Key(code: 8, name: "C")])
    private static let functionKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]

    public var isChord: Bool { keys.count == 2 }

    public var label: String {
        let symbols: [(KeyCombo.Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + keys.map(\.name).joined(separator: " + ")
    }

    /// Why this can't be the shortcut, or nil when it can.
    public var problem: String? {
        if keys.contains(where: { $0.code == 53 }) { return "Esc already stops what it's doing." }
        if keys.count == 2 {
            if keys[0].code == keys[1].code { return "Pick two different keys." }
            return modifiers.isEmpty ? nil : "Use two plain keys, or one key with ⌃, ⌥ or ⌘."
        }
        guard let key = keys.first, keys.count == 1 else { return "Press two keys together, or one key with ⌃, ⌥ or ⌘." }
        if Self.functionKeys.contains(key.code) { return nil }
        if modifiers.isSubset(of: [.shift]) { return "One key alone would get in the way of typing. Press two together, or add ⌃, ⌥ or ⌘." }
        if modifiers == [.command] { return "Apps use ⌘ with one key for their own shortcuts. Add ⌃, ⌥ or ⇧." }
        return nil
    }
}

/// Tells two keys pressed together from the same two keys in ordinary typing.
/// They have to go down almost at once, and not in the middle of a word.
public struct ChordDetector: Sendable {
    public enum Verdict: Equatable, Sendable {
        case pass
        /// Keep this key back for `window` seconds, then ask `giveUp`.
        case hold
        /// Deliver the key that was kept back, then this one.
        case passBoth
        case swallow, press, release
    }

    private enum State { case idle, waiting(UInt16, since: TimeInterval), pressed(down: Set<UInt16>, isReleased: Bool) }
    public static let window: TimeInterval = 0.08
    static let quiet: TimeInterval = 0.3
    private let keys: Set<UInt16>
    private var state = State.idle
    private var lastTyped = -TimeInterval.infinity

    public init(keys: Set<UInt16>) { self.keys = keys }

    public mutating func handle(key: UInt16, isDown: Bool, isRepeat: Bool = false, hasModifiers: Bool = false, at time: TimeInterval) -> Verdict {
        let isNewPress = isDown && !isRepeat
        if case .pressed(var down, let isReleased) = state, keys.contains(key) {
            // Pressed again without coming up: the release got lost, so start over instead of eating keys.
            if isNewPress, down.contains(key) {
                state = .idle
            } else {
                if isNewPress { down.insert(key) } else if !isDown { down.remove(key) }
                state = down.isEmpty ? .idle : .pressed(down: down, isReleased: isReleased || !isDown)
                return !isDown && !isReleased ? .release : .swallow
            }
        }
        if case .waiting(let first, let since) = state {
            if isNewPress, key != first, keys.contains(key), !hasModifiers, time - since <= Self.window {
                state = .pressed(down: keys, isReleased: false)
                return .press
            }
            state = .idle
            lastTyped = time
            return .passBoth
        }
        if case .idle = state, isNewPress, keys.contains(key), !hasModifiers, time - lastTyped >= Self.quiet {
            state = .waiting(key, since: time)
            return .hold
        }
        if isDown { lastTyped = time }
        return .pass
    }

    /// The other key didn't come. True when a key was kept back and has to be delivered now.
    public mutating func giveUp(at time: TimeInterval) -> Bool {
        guard case .waiting = state else { return false }
        state = .idle
        lastTyped = time
        return true
    }

    /// Forgets everything. True when the shortcut was down, so its release has to be reported.
    public mutating func reset() -> Bool {
        defer { state = .idle }
        if case .pressed(_, isReleased: false) = state { return true }
        return false
    }
}

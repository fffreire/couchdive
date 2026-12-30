import Foundation

/// Tells the person's words from the app's own voice coming back through the microphone.
public enum Echo {
    private static let interruptions: Set<String> = ["stop", "wait", "cancel", "no", "yes", "yeah", "ok", "okay", "hold", "quiet", "enough"]

    /// What the person said while the app was saying `spoken`, or an empty string if it only heard itself.
    public static func personWords(in heard: String, whileSaying spoken: String) -> String {
        guard !spoken.isEmpty else { return heard }
        let own = Set(spoken.split(separator: " ").map(key))
        let words = heard.split(separator: " ")
        let isNew = words.map { !key($0).isEmpty && !own.contains(key($0)) }
        guard let first = isNew.firstIndex(of: true) else { return "" }
        let new = zip(words, isNew).filter(\.1).map { key($0.0) }
        // One stray word is usually its own voice, misheard.
        guard new.count > 1 || interruptions.contains(new[0]) else { return "" }
        return words[first...].joined(separator: " ")
    }

    private static func key(_ word: Substring) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

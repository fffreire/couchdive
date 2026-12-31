import Foundation

/// Tells the person's words from the app's own voice coming back through the microphone.
public enum Echo {
    private static let interruptions: Set<String> = ["stop", "wait", "cancel", "no", "yes", "yeah", "ok", "okay", "hold", "quiet", "enough"]

    /// What the person said while the app was saying `spoken`, or an empty string if it only heard itself.
    /// The recogniser writes the same speech differently ("deal-finding", "deal finding"), so it compares by order and by sound, not word for word.
    public static func personWords(in heard: String, whileSaying spoken: String) -> String {
        let own = tokens(spoken)
        guard !own.isEmpty else { return heard }
        let words = heard.split(separator: " ")
        // Which of the heard words each token came from.
        let parts = words.enumerated().flatMap { index, word in tokens(String(word)).map { (index: index, token: $0) } }
        let said = parts.map(\.token)
        guard !said.isEmpty else { return "" }

        let match = align(said, own)
        var isPersons = match.map { $0 == nil }
        for run in runs(of: true, in: isPersons) {
            // What it was saying between the words around this stretch.
            let before = run.lowerBound > 0 ? match[run.lowerBound - 1]! + 1 : nil
            let after = run.upperBound < said.count ? match[run.upperBound]! : nil
            let reach = run.count + 3
            let start = before ?? max(0, (after ?? 0) - reach), end = after ?? min(own.count, start + reach)
            if start < end, soundsLike(said[run].joined(), own[start..<end].map { $0 }) { run.forEach { isPersons[$0] = false } }
        }

        // One odd word in the middle of its own sentence is a misheard one.
        for run in runs(of: true, in: isPersons) where run.count == 1 && !interruptions.contains(said[run.lowerBound]) {
            let next = isPersons[run.upperBound...].prefix { !$0 }
            if next.count >= 2 { isPersons[run.lowerBound] = false }
        }

        let new = zip(said, isPersons).filter(\.1).map(\.0)
        guard let first = isPersons.firstIndex(of: true) else { return "" }
        if !new.contains(where: interruptions.contains) {
            // A stray word or two is its own voice, misheard.
            if new.count == 1 || new.count == 2 && said.count >= 8 { return "" }
        }
        // The person uses some of the same words. A longer stretch of them is the app again.
        for run in runs(of: false, in: isPersons) where run.lowerBound > first && run.count < 4 { run.forEach { isPersons[$0] = true } }
        let kept = Set(zip(parts, isPersons).filter(\.1).map(\.0.index))
        return words.indices.filter(kept.contains).map { String(words[$0]) }.joined(separator: " ")
    }

    /// Whether saying `text` would repeat something it already said.
    public static func repeats(_ text: String, _ earlier: [String]) -> Bool {
        let new = tokens(text)
        return !new.isEmpty && earlier.contains { line in
            let old = tokens(line)
            // Another number or name makes it another answer.
            return new == old || new.count > 5 && Set(new).isSubset(of: Set(old))
        }
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .split { !$0.isLetter && !$0.isNumber }
            .flatMap { word -> [String] in
                guard let number = Int(word) else { return [String(word)] }
                let formatter = NumberFormatter()
                formatter.locale = Locale(identifier: "en")
                formatter.numberStyle = .spellOut
                return (formatter.string(from: number as NSNumber) ?? String(word)).split { !$0.isLetter }.map(String.init)
            }
    }

    /// For each heard token, the spoken one it matches, in order.
    private static func align(_ heard: [String], _ spoken: [String]) -> [Int?] {
        func score(_ a: String, _ b: String) -> Double {
            if a == b { return 1 }
            return min(a.count, b.count) >= 4 && similarity(a, b) >= 0.6 ? 0.7 : 0
        }
        let n = heard.count, m = spoken.count
        var best = Array(repeating: Array(repeating: 0.0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                let s = score(heard[i], spoken[j])
                best[i][j] = max(best[i + 1][j], best[i][j + 1], s > 0 ? s + best[i + 1][j + 1] : 0)
            }
        }
        var match = [Int?](repeating: nil, count: n)
        var i = 0, j = 0
        while i < n, j < m {
            let s = score(heard[i], spoken[j])
            if s > 0, best[i][j] == s + best[i + 1][j + 1] { match[i] = j; i += 1; j += 1 }
            else if best[i][j] == best[i + 1][j] { i += 1 } else { j += 1 }
        }
        return match
    }

    private static func soundsLike(_ heard: String, _ spoken: [String]) -> Bool {
        for start in spoken.indices {
            var piece = ""
            for end in start..<spoken.count {
                piece += spoken[end]
                if similarity(heard, piece) >= 0.55 { return true }
                if piece.count > heard.count * 2 { break }
            }
        }
        return false
    }

    /// 1 for the same letters, 0 for nothing in common.
    private static func similarity(_ a: String, _ b: String) -> Double {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? diagonal : diagonal + 1
                diagonal = row[j]
                row[j] = min(cost, row[j] + 1, row[j - 1] + 1)
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }

    private static func runs(of value: Bool, in list: [Bool]) -> [Range<Int>] {
        var found: [Range<Int>] = [], start: Int?
        for i in 0...list.count {
            if i < list.count, list[i] == value { start = start ?? i } else if let from = start { found.append(from..<i); start = nil }
        }
        return found
    }
}

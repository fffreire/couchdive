import Foundation

public enum Answer: Equatable, Sendable { case yes, no, unclear }

/// Rules that hold no matter what the model says.
public enum Safety {
    static let riskyWords: Set<String> = [
        "send", "pay", "buy", "bin", "lixo", "papelera", "purchase", "order", "checkout", "delete", "remove", "erase", "trash", "publish", "post",
        "submit", "transfer", "confirm", "unsubscribe", "uninstall", "reset", "share", "merge", "deploy", "sign",
        "enviar", "pagar", "comprar", "apagar", "excluir", "deletar", "eliminar", "publicar", "confirmar", "borrar",
    ]
    /// Apps where Return sends a message or runs a command.
    static let chats = ["mobilesms", "slack", "discord", "whatsapp", "telegram", "teams", "messenger", "signal"]
    static let terminals = ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty"]
    /// A button with one of these does more than send a message or a file.
    static let moreThanSending = riskyWords.subtracting(["send", "enviar"])
        .union(["money", "payment", "cash", "funds", "install", "run", "dinheiro", "pagamento", "dinero", "pago", "instalar"])

    /// Whether to ask first, once the person has chosen to skip the question for messages and uploads they asked for.
    public static func needsApproval(_ action: Action, elementLabel: String?, dropLabel: String? = nil, appBundleID: String?, sendsWhenAsked: Bool) -> Bool {
        guard needsApproval(action, elementLabel: elementLabel, dropLabel: dropLabel, appBundleID: appBundleID) else { return false }
        guard sendsWhenAsked, action.askedFor != nil, !matches(appBundleID, terminals) else { return true }
        switch action.kind {
        case .click, .doubleClick:
            // The button has to look the part. One it can't read still asks.
            let label = words(elementLabel ?? "")
            return label.isEmpty || label.contains(where: moreThanSending.contains)
        case .key:
            return KeyCombo(action.text ?? "")?.key != "return"
        case .type:
            return false
        case .drag:
            return action.askedFor != .upload || isRiskyDrop(dropLabel)
        case .rightClick, .scroll, .openApp, .openURL, .wait:
            return true
        }
    }

    public static func needsApproval(_ action: Action, elementLabel: String?, dropLabel: String? = nil, appBundleID: String?) -> Bool {
        if action.risky { return true }
        switch action.kind {
        case .click, .doubleClick:
            // Longer labels are content, such as a mail row that mentions an order, not a button.
            let label = words(elementLabel ?? "")
            return label.count <= 6 && label.contains { riskyWords.contains($0) }
        case .key:
            guard let combo = KeyCombo(action.text ?? "") else { return false }
            if combo.key == "delete" && combo.modifiers.contains(.command) { return true }
            guard combo.key == "return" else { return false }
            return combo.modifiers.contains(.command) || isReturnRisky(appBundleID)
        case .type:
            return (action.text ?? "").contains { $0.isNewline } && isReturnRisky(appBundleID)
        case .drag:
            return isRiskyDrop(dropLabel)
        case .rightClick, .scroll, .openApp, .openURL, .wait:
            return false
        }
    }

    public static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Anything that isn't clearly a yes is not a yes.
    public static func answer(_ spoken: String) -> Answer {
        let said = words(spoken)
        let no: Set = ["no", "nope", "don't", "dont", "not", "stop", "cancel", "wait", "never", "não", "nao", "para", "espera"]
        let yes: Set = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go", "sim", "pode", "claro", "sí", "si"]
        if said.contains(where: no.contains) { return .no }
        return said.count <= 6 && said.contains(where: yes.contains) ? .yes : .unclear
    }

    public static func isStop(_ spoken: String) -> Bool {
        let said = words(spoken)
        return said.count <= 3 && ["stop", "cancel", "enough", "quiet", "para", "chega"].contains(said.first ?? "")
    }

    /// Turns hands-free listening off.
    public static func isGoodbye(_ spoken: String) -> Bool {
        let said = words(spoken).joined(separator: " ")
        return ["stop listening", "go to sleep", "para de ouvir", "pare de ouvir", "deja de escuchar"].contains { said.hasPrefix($0) || said.hasSuffix($0) }
    }

    /// One stray word, such as a cough heard as "the", isn't worth waking up for.
    public static func isWorthAnswering(_ spoken: String) -> Bool { words(spoken).count > 1 }

    /// Such as the Trash.
    private static func isRiskyDrop(_ label: String?) -> Bool {
        let label = words(label ?? "")
        return label.count <= 6 && label.contains(where: riskyWords.contains)
    }

    private static func isReturnRisky(_ bundleID: String?) -> Bool {
        matches(bundleID, chats + terminals)
    }

    private static func matches(_ bundleID: String?, _ apps: [String]) -> Bool {
        let id = (bundleID ?? "").lowercased()
        return apps.contains { id.contains($0) }
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && $0 != "'" }.map(String.init)
    }
}

public struct KeyCombo: Equatable, Sendable {
    public enum Modifier: String, Sendable { case command, shift, option, control }
    public let key: String
    public let modifiers: Set<Modifier>

    /// Parses "cmd+shift+t" or "return".
    public init?(_ text: String) {
        var parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.popLast(), !last.isEmpty else { return nil }
        let names: [String: Modifier] = ["cmd": .command, "command": .command, "shift": .shift, "alt": .option,
                                         "opt": .option, "option": .option, "ctrl": .control, "control": .control]
        var found: Set<Modifier> = []
        for part in parts {
            guard let modifier = names[part] else { return nil }
            found.insert(modifier)
        }
        let aliases = ["enter": "return", "backspace": "delete", "esc": "escape"]
        key = aliases[last] ?? last
        modifiers = found
    }
}

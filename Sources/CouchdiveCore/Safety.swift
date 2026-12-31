import Foundation

public enum Answer: Equatable, Sendable { case yes, no, unclear }

/// How often it asks before doing something that can't easily be taken back.
public enum Protection: String, CaseIterable, Sendable {
    /// Never.
    case low
    /// Only when a lot depends on it, or when it wasn't the person's idea.
    case medium
    /// Every time, but only at the step that makes it happen.
    case high
}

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
    /// Worth a second yes even when the person asked for it.
    static let bigWords: Set<String> = ["pay", "buy", "purchase", "order", "checkout", "transfer", "money", "payment", "cash", "funds", "subscribe",
                                        "publish", "merge", "deploy", "ad", "ads", "campaign",
                                        "pagar", "comprar", "dinheiro", "pagamento", "dinero", "pago", "publicar", "campanha", "anúncio"]
    /// Buttons that do it rather than lead there.
    static let finalWords: Set<String> = ["send", "submit", "confirm", "post", "enviar", "confirmar"]
    static let bigPlaces = ["pull request", "ads manager", "gerenciador de anúncios"]

    /// Whether to ask first.
    public static func needsApproval(_ action: Action, elementLabel: String?, dropLabel: String? = nil, appBundleID: String?,
                                     windowTitle: String, protection: Protection) -> Bool {
        if protection == .low { return false }
        if action.doubleCheck == true { return true }
        guard needsApproval(action, elementLabel: elementLabel, dropLabel: dropLabel, appBundleID: appBundleID) else { return false }
        guard action.askedFor == true else { return true }
        if protection == .high {
            // A button that only leads there, such as Share opening a menu. The step that shares is still asked about.
            let isClick = action.kind == .click || action.kind == .doubleClick
            return action.risky || !isClick || isBig(elementLabel) || words(elementLabel ?? "").contains(where: finalWords.contains)
        }
        let title = windowTitle.lowercased()
        return isBig(elementLabel) || isBig(dropLabel) || bigPlaces.contains(where: title.contains)
    }

    /// Longer labels are content, such as a mail about an order.
    private static func isBig(_ label: String?) -> Bool {
        let label = words(label ?? "")
        return label.count <= 6 && label.contains(where: bigWords.contains)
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

    /// Turns hands-free listening off: "stop listening", "ok, you can stop hearing me now".
    public static func isGoodbye(_ spoken: String) -> Bool {
        let said = words(spoken)
        // About listening, or for someone else.
        let others: Set = ["don't", "dont", "not", "never", "why", "when", "if", "did", "does", "tell", "say", "type", "write", "ask", "não", "nao"]
        guard said.count <= 12, !said.contains(where: others.contains) else {
            return ["don't listen", "dont listen", "do not listen"].contains { said.joined(separator: " ").hasPrefix($0) && said.count <= 5 }
        }
        let fillers: Set = ["please", "now", "me", "to", "us", "the", "your", "thanks", "thank", "you", "couchdive", "for", "a", "bit", "while", "today", "okay", "ok"]
        let command = said.filter { !fillers.contains($0) }.joined(separator: " ")
        return ["stop listening", "stop hearing", "go sleep", "turn off listening", "turn listening off", "turn off hearing", "turn hearing off",
                "turn off mic", "turn mic off", "turn off microphone", "turn microphone off", "mute yourself",
                "para de ouvir", "pare de ouvir", "pode parar de ouvir", "deja de escuchar"].contains { command == $0 || command.hasSuffix(" " + $0) }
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
    public enum Modifier: String, Codable, Sendable { case command, shift, option, control }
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

import Foundation

public struct Action: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case click, doubleClick = "double_click", rightClick = "right_click"
        case type, key, scroll, openApp = "open_app", openURL = "open_url", wait
    }
    public var kind: Kind
    public var element: Int?
    public var x: Double?
    public var y: Double?
    public var text: String?
    public var risky: Bool

    public init(kind: Kind, element: Int? = nil, x: Double? = nil, y: Double? = nil, text: String? = nil, risky: Bool = false) {
        self.kind = kind; self.element = element; self.x = x; self.y = y; self.text = text; self.risky = risky
    }
}

/// One turn of the model: what to say out loud, then what to do.
public struct Step: Codable, Equatable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable { case working, ask, done }
    public var say: String
    public var status: Status
    public var actions: [Action]

    public init(say: String, status: Status, actions: [Action]) {
        self.say = say; self.status = status; self.actions = actions
    }

    /// `say` comes first so it can be spoken while the rest is still streaming in.
    public static let schema = """
    {"type":"object","additionalProperties":false,"required":["say","status","actions"],"properties":{\
    "say":{"type":"string"},\
    "status":{"type":"string","enum":["working","ask","done"]},\
    "actions":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["kind","risky"],"properties":{\
    "kind":{"type":"string","enum":["click","double_click","right_click","type","key","scroll","open_app","open_url","wait"]},\
    "element":{"type":"integer"},"x":{"type":"number"},"y":{"type":"number"},"text":{"type":"string"},"risky":{"type":"boolean"}}}}}}
    """
}

/// Reads the `say` value out of a step while its JSON is still arriving.
public enum PartialSay {
    /// nil until the whole `say` string is in.
    public static func complete(in json: String) -> String? {
        guard let key = json.range(of: #"^\s*\{\s*"say"\s*:\s*""#, options: .regularExpression) else { return nil }
        var escaped = false
        var end = key.upperBound
        while end < json.endIndex {
            let c = json[end]
            if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" {
                return try? JSONDecoder().decode(String.self, from: Data(("\"" + json[key.upperBound...end]).utf8))
            }
            end = json.index(after: end)
        }
        return nil
    }
}

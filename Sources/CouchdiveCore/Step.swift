import Foundation

public struct Action: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case click, doubleClick = "double_click", rightClick = "right_click"
        case drag, type, key, scroll, openApp = "open_app", openURL = "open_url", wait
    }
    public var kind: Kind
    public var element: Int?
    public var x: Double?
    public var y: Double?
    /// Where a drag ends.
    public var toElement: Int?
    public var toX: Double?
    public var toY: Double?
    public var text: String?
    public var risky: Bool
    /// The person's own words asked for exactly this.
    public var askedFor: Bool?
    /// Worth a second yes even then: money, or something live that others depend on.
    public var doubleCheck: Bool?
    /// Borrow the person's own pointer, for the few things the second one can't do.
    public var realPointer: Bool?

    enum CodingKeys: String, CodingKey { case kind, element, x, y, toElement = "to_element", toX = "to_x", toY = "to_y", text, risky, askedFor = "asked_for", doubleCheck = "double_check", realPointer = "real_pointer" }

    public init(kind: Kind, element: Int? = nil, x: Double? = nil, y: Double? = nil, toElement: Int? = nil, toX: Double? = nil, toY: Double? = nil,
                text: String? = nil, risky: Bool = false, askedFor: Bool? = nil, doubleCheck: Bool? = nil, realPointer: Bool? = nil) {
        self.kind = kind; self.element = element; self.x = x; self.y = y
        self.toElement = toElement; self.toX = toX; self.toY = toY; self.text = text; self.risky = risky; self.askedFor = askedFor; self.doubleCheck = doubleCheck; self.realPointer = realPointer
    }
}

/// One turn of the model: what to say out loud, then what to do.
public struct Step: Codable, Equatable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case working, ask, answer, problem, done, stopListening = "stop_listening"
        /// Everything else is only shown on screen.
        public var isSpoken: Bool { self == .ask || self == .answer || self == .problem }
    }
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
    "status":{"type":"string","enum":["working","ask","answer","problem","done","stop_listening"]},\
    "actions":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["kind","risky"],"properties":{\
    "kind":{"type":"string","enum":["click","double_click","right_click","drag","type","key","scroll","open_app","open_url","wait"]},\
    "element":{"type":"integer"},"x":{"type":"number"},"y":{"type":"number"},\
    "to_element":{"type":"integer"},"to_x":{"type":"number"},"to_y":{"type":"number"},"text":{"type":"string"},"risky":{"type":"boolean"},"asked_for":{"type":"boolean"},"double_check":{"type":"boolean"},"real_pointer":{"type":"boolean"}}}}}}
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

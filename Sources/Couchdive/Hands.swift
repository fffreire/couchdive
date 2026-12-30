import AppKit
import Carbon.HIToolbox
import CouchdiveCore

/// Moves the real pointer and keyboard the way a person would, and lets go the moment a person takes over.
@MainActor
final class Hands {
    static let ownEventTag: Int64 = 0x0C0C4
    private var motion = HumanMotion(random: SystemRandomNumberGenerator())
    private let source: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = ownEventTag
        return source
    }()
    private(set) var lastPersonInput = Date.distantPast
    private var monitor: Any?
    var onEscape: () -> Void = {}
    /// Replaced by the self-check, which must not move the real pointer.
    var post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }

    /// Called before every request: a monitor added before Accessibility was granted stays deaf.
    func watchPerson() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.ownEventTag else { return }
            let isEscape = event.type == .keyDown && event.keyCode == UInt16(kVK_Escape)
            let isNudge = event.type == .mouseMoved && hypot(event.deltaX, event.deltaY) < 3
            MainActor.assumeIsolated {
                if isEscape { self?.onEscape() } else if !isNudge { self?.lastPersonInput = Date() }
            }
        }
    }

    func perform(_ action: Action, in view: Observation) async throws {
        try await waitForQuietHands()
        let started = Date()
        switch action.kind {
        case .click, .doubleClick, .rightClick:
            try await click(action, in: view, started: started)
        case .drag:
            let from = try target(of: action, in: view), to = try dropTarget(of: action, in: view)
            let start = motion.clickPoint(in: from)
            try await move(to: start, size: from.size, started: started)
            guard frontApp() == view.pid else { throw CouchError("Another app came to the front, so I didn't drag anything.") }
            try await drag(from: start, to: to, started: started)
        case .type:
            try await type(action.text ?? "", pid: view.pid, started: started)
        case .key:
            guard frontApp() == view.pid else { throw CouchError("Another app came to the front, so I didn't press anything.") }
            try press(action.text ?? "")
        case .scroll:
            try await scroll(action, in: view, started: started)
        case .openApp:
            try await open(app: action.text ?? "")
        case .openURL:
            guard let url = Safety.webURL(action.text ?? "") else { throw CouchError("That isn't a web link I can open.") }
            NSWorkspace.shared.open(url)
        case .wait:
            try await Task.sleep(for: .seconds(1.5))
        }
        try await Task.sleep(for: .seconds(motion.pauseBetweenActions()))
    }

    func label(for action: Action, in view: Observation) -> String? {
        if let id = action.element { return view.elements.first { $0.id == id }.map { Accessibility.label($0.element) } }
        guard let x = action.x, let y = action.y else { return nil }
        return Accessibility.label(at: view.screenPoint(imageX: x, imageY: y))
    }

    func dropLabel(for action: Action, in view: Observation) -> String? {
        guard action.kind == .drag, let end = try? dropTarget(of: action, in: view) else { return nil }
        return Accessibility.label(at: CGPoint(x: end.midX, y: end.midY))
    }

    private func dropTarget(of action: Action, in view: Observation) throws -> CGRect {
        guard action.toElement != nil || action.toX != nil && action.toY != nil else { throw CouchError("That drag had nowhere to go.") }
        return try target(of: Action(kind: .drag, element: action.toElement, x: action.toX, y: action.toY), in: view)
    }

    /// Holds the button from one point to another. If it can't finish, it puts things back where they were.
    func drag(from start: CGPoint, to target: CGRect, started: Date) async throws {
        let end = motion.clickPoint(in: target)
        mouse(.leftMouseDown, at: start, count: 1)
        do {
            // Some lists only let go of an item after a short press.
            try await Task.sleep(for: .seconds(0.12 + motion.holdTime()))
            for sample in motion.path(from: start, to: end, targetSize: target.size) {
                // A little slower than a plain move, the way people carry things.
                try await Task.sleep(for: .seconds(sample.delay * 1.6))
                try checkPerson(since: started)
                mouse(.leftMouseDragged, at: sample.point)
            }
            // Drop spots need a moment to notice.
            try await Task.sleep(for: .seconds(0.2 + motion.pauseBeforeClick()))
            try checkPerson(since: started)
        } catch {
            mouse(.leftMouseDragged, at: start)
            await pause(0.1)
            mouse(.leftMouseUp, at: start, count: 1)
            throw error
        }
        mouse(.leftMouseUp, at: end, count: 1)
    }

    private func click(_ action: Action, in view: Observation, started: Date) async throws {
        let rect = try target(of: action, in: view)
        var point = motion.clickPoint(in: rect)
        try await move(to: point, size: rect.size, started: started)
        let role = view.elements.first { $0.id == action.element }?.role ?? ""
        let isMenu = ["PopUpButton", "MenuButton", "MenuItem", "MenuBarItem", "ComboBox"].contains(role)
        try await Task.sleep(for: .seconds(motion.pauseBeforeClick(onMenu: isMenu)))
        // Pages shift while they load. If the control moved, follow it.
        let now = try target(of: action, in: view)
        if !now.contains(point) {
            point = motion.clickPoint(in: now)
            try await move(to: point, size: now.size, started: started)
        }
        try checkPerson(since: started)
        guard frontApp() == view.pid else { throw CouchError("Another app came to the front, so I didn't click.") }

        let (button, down, up): (CGMouseButton, CGEventType, CGEventType) = action.kind == .rightClick
            ? (.right, .rightMouseDown, .rightMouseUp) : (.left, .leftMouseDown, .leftMouseUp)
        for count in 1...(action.kind == .doubleClick ? 2 : 1) {
            mouse(down, at: point, button: button, count: count)
            // Uncancellable on purpose: a pressed button must always be released.
            await pause(motion.holdTime())
            mouse(up, at: point, button: button, count: count)
            if action.kind == .doubleClick, count == 1 { await pause(0.07) }
        }
    }

    /// The control's place right now, or a small area around a pixel target.
    private func target(of action: Action, in view: Observation) throws -> CGRect {
        if let id = action.element {
            guard let item = view.elements.first(where: { $0.id == id }) else { throw CouchError("Control \(id) isn't on the screen.") }
            guard let frame = Accessibility.frame(item.element), frame.width > 0 else { throw CouchError("\(item.label) is gone.") }
            let visible = frame.intersection(view.display)
            guard !visible.isEmpty else { throw CouchError("\(item.label) is off the screen.") }
            return visible
        }
        guard let x = action.x, let y = action.y else { throw CouchError("That click had no target.") }
        let point = view.screenPoint(imageX: x, imageY: y)
        return CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)
    }

    private func move(to point: CGPoint, size: CGSize, started: Date) async throws {
        let start = CGEvent(source: nil)?.location ?? point
        for sample in motion.path(from: start, to: point, targetSize: size) {
            try await Task.sleep(for: .seconds(sample.delay))
            try checkPerson(since: started)
            mouse(.mouseMoved, at: sample.point)
        }
    }

    private func scroll(_ action: Action, in view: Observation, started: Date) async throws {
        if action.element != nil || action.x != nil {
            let rect = try target(of: action, in: view)
            try await move(to: motion.clickPoint(in: rect), size: rect.size, started: started)
        }
        let direction: Int32 = (action.text ?? "down").lowercased().contains("up") ? 1 : -1
        for _ in 0..<Int.random(in: 9...13) {
            try checkPerson(since: started)
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: direction * Int32.random(in: 35...60), wheel2: 0, wheel3: 0)
            event?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(Int.random(in: 12...30)))
        }
    }

    private func type(_ text: String, pid: pid_t, started: Date) async throws {
        for character in text {
            try checkPerson(since: started)
            guard frontApp() == pid else { throw CouchError("Another app came to the front, so I stopped typing.") }
            // Checked per key because focus can jump into a password box halfway through.
            if IsSecureEventInputEnabled() || Accessibility.focusedElement(pid: pid).map(Accessibility.isPasswordField) == true {
                throw CouchError("That's a password field. You'll have to type that one yourself.")
            }
            if character.isNewline {
                postKey(CGKeyCode(kVK_Return), flags: [])
            } else {
                for isDown in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                    let units = Array(String(character).utf16)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.post(tap: .cghidEventTap)
                }
            }
            try await Task.sleep(for: .seconds(motion.keyDelay(textLength: text.count)))
        }
    }

    private func press(_ text: String) throws {
        guard let combo = KeyCombo(text), let code = Self.keyCodes[combo.key] else { throw CouchError("I don't know the shortcut \(text).") }
        let flags: [KeyCombo.Modifier: CGEventFlags] = [.command: .maskCommand, .shift: .maskShift, .option: .maskAlternate, .control: .maskControl]
        postKey(CGKeyCode(code), flags: combo.modifiers.reduce(into: []) { $0.formUnion(flags[$1] ?? []) })
    }

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private func open(app name: String) async throws {
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        let file = (name as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") + ".app"
        guard let path = folders.map({ "\($0)/\(file)" }).first(where: FileManager.default.fileExists) else {
            throw CouchError("I can't find an app called \(name).")
        }
        _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
        try await Task.sleep(for: .seconds(0.8))
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, count: Int = 0) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        if count > 0 { event?.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
        if let event { post(event) }
    }

    func waitForQuietHands() async throws {
        while Date().timeIntervalSince(lastPersonInput) < 1.5 { try await Task.sleep(for: .milliseconds(100)) }
    }

    private func checkPerson(since started: Date) throws {
        try Task.checkCancellation()
        if lastPersonInput > started { throw PersonTookOver() }
    }

    private func pause(_ seconds: Double) async {
        await withCheckedContinuation { done in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }

    private func frontApp() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private static let keyCodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
        "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
        "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
        "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
        "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "escape": kVK_Escape,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
    ]
}

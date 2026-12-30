import AppKit
import ApplicationServices
import CouchdiveCore
import ScreenCaptureKit

struct ScreenElement {
    let id: Int
    let element: AXUIElement
    let role: String
    let label: String
    let frame: CGRect
}

struct Observation {
    let jpeg: Data
    let imageSize: CGSize
    /// The captured display, in global top-left coordinates.
    let display: CGRect
    let appName: String
    let bundleID: String?
    let pid: pid_t
    let windowTitle: String
    let elements: [ScreenElement]

    func screenPoint(imageX: Double, imageY: Double) -> CGPoint {
        CGPoint(x: display.minX + min(max(imageX, 0), imageSize.width - 1) * display.width / imageSize.width,
                y: display.minY + min(max(imageY, 0), imageSize.height - 1) * display.height / imageSize.height)
    }

    var summary: String {
        let scaleX = imageSize.width / display.width, scaleY = imageSize.height / display.height
        let lines = elements.map { item in
            let x = Int((item.frame.midX - display.minX) * scaleX), y = Int((item.frame.midY - display.minY) * scaleY)
            return "[\(item.id)] \(item.role) \"\(item.label)\" at \(x),\(y)"
        }
        return """
        Front app: \(appName). Window: \(windowTitle)
        Screenshot: \(Int(imageSize.width))x\(Int(imageSize.height)) pixels.
        Controls:
        \(lines.isEmpty ? "(none reported, use x,y from the screenshot)" : lines.joined(separator: "\n"))
        """
    }
}

enum Accessibility {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? { value(element, attribute) as? String }

    static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let found = value(parent, attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func isPasswordField(_ element: AXUIElement) -> Bool {
        string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
    }

    static func focusedElement(pid: pid_t) -> AXUIElement? {
        element(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
    }

    /// The label of the control under a point, for clicks aimed by pixel.
    static func label(at point: CGPoint) -> String? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found) == .success,
              let found else { return nil }
        return label(found)
    }

    static func label(_ element: AXUIElement) -> String {
        var parts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].compactMap { string(element, $0) }
        if !isPasswordField(element), let value = string(element, kAXValueAttribute) { parts.append(value) }
        if parts.allSatisfy(\.isEmpty), let help = string(element, kAXHelpAttribute) { parts.append(help) }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " | ").replacingOccurrences(of: "\n", with: " ")
        return String(text.prefix(90))
    }
}

/// Looks at the display with the front window: one screenshot plus the list of controls.
enum Eyes {
    private static let usefulRoles: Set<String> = [
        kAXButtonRole, "AXLink", kAXTextFieldRole, kAXTextAreaRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, kAXMenuItemRole, kAXMenuBarItemRole, kAXComboBoxRole, kAXSliderRole, kAXDisclosureTriangleRole,
        kAXRowRole, kAXCellRole, "AXSwitch", "AXTab",
    ]

    static func look() async throws -> Observation {
        guard CGPreflightScreenCaptureAccess() else {
            throw CouchError("I can't see the screen. Turn on Screen Recording for Couchdive in System Settings, then reopen me.")
        }
        guard AXIsProcessTrusted() else {
            throw CouchError("I can't use the mouse yet. Turn on Accessibility for Couchdive in System Settings.")
        }
        guard let app = NSWorkspace.shared.frontmostApplication else { throw CouchError("I can't tell which app is in front.") }
        let pid = app.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        // Electron apps only describe their controls after being asked.
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let window = Accessibility.element(appElement, kAXFocusedWindowAttribute)
        let windowFrame = window.flatMap(Accessibility.frame)

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let anchor = windowFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { $0.frame.contains(anchor) }) ?? content.displays.first else {
            throw CouchError("I can't find a display.")
        }
        let ownApps = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let size = ImageSize.fitting(display.frame.size)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw CouchError("The screenshot couldn't be read.")
        }
        let roots = [window, Accessibility.element(appElement, kAXMenuBarAttribute)].compactMap { $0 }
        return Observation(jpeg: jpeg, imageSize: CGSize(width: image.width, height: image.height), display: display.frame,
                           appName: app.localizedName ?? "unknown", bundleID: app.bundleIdentifier, pid: pid,
                           windowTitle: window.flatMap { Accessibility.string($0, kAXTitleAttribute) } ?? "",
                           elements: controls(in: roots, visible: display.frame))
    }

    private static func controls(in roots: [AXUIElement], visible: CGRect) -> [ScreenElement] {
        var queue = roots, next = 0
        var found: [ScreenElement] = []
        let deadline = Date().addingTimeInterval(0.8)
        while next < queue.count, next < 4000, found.count < 250, Date() < deadline {
            let element = queue[next]
            next += 1
            let role = Accessibility.string(element, kAXRoleAttribute) ?? ""
            let frame = Accessibility.frame(element)
            if usefulRoles.contains(role), let frame, frame.width > 2, frame.height > 2, visible.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                let suffix = Accessibility.isPasswordField(element) ? " (password)" : ""
                found.append(ScreenElement(id: found.count + 1, element: element, role: String(role.dropFirst(2)) + suffix,
                                           label: Accessibility.label(element), frame: frame))
            }
            // Closed menus would add hundreds of items nobody can see.
            if role == kAXMenuBarItemRole, Accessibility.value(element, kAXSelectedAttribute) as? Bool != true { continue }
            let children = Accessibility.value(element, kAXVisibleChildrenAttribute) ?? Accessibility.value(element, kAXChildrenAttribute)
            queue += children as? [AXUIElement] ?? []
        }
        return found
    }
}

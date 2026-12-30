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
    /// The part of the screen in the picture, in global top-left coordinates.
    let display: CGRect
    let appName: String
    let bundleID: String?
    let app: NSRunningApplication
    var pid: pid_t { app.processIdentifier }
    let windowTitle: String
    /// Another app's window is over it.
    let isCovered: Bool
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
    /// With a pid, only that app counts, even when another window covers it.
    static func label(at point: CGPoint, pid: pid_t?) -> String? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(pid.map(AXUIElementCreateApplication) ?? AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found) == .success,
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

/// Looks at the app it works in, also when that is behind others: one screenshot plus the list of controls.
enum Eyes {
    private static let usefulRoles: Set<String> = [
        kAXButtonRole, "AXLink", kAXTextFieldRole, kAXTextAreaRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, kAXMenuItemRole, kAXMenuBarItemRole, kAXComboBoxRole, kAXSliderRole, kAXDisclosureTriangleRole,
        kAXRowRole, kAXCellRole, "AXSwitch", "AXTab",
    ]

    static func look(at target: NSRunningApplication? = nil) async throws -> Observation {
        guard CGPreflightScreenCaptureAccess() else {
            throw CouchError("I can't see the screen. Turn on Screen Recording for Couchdive in System Settings, then reopen me.")
        }
        guard AXIsProcessTrusted() else {
            throw CouchError("I can't use the mouse yet. Turn on Accessibility for Couchdive in System Settings.")
        }
        guard let app = target ?? NSWorkspace.shared.frontmostApplication else { throw CouchError("I can't tell which app is in front.") }
        let pid = app.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        // Electron apps only describe their controls after being asked.
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let window = Accessibility.element(appElement, kAXFocusedWindowAttribute) ?? Accessibility.element(appElement, kAXMainWindowAttribute)
            ?? (Accessibility.value(appElement, kAXWindowsAttribute) as? [AXUIElement])?.first
        let windowFrame = window.flatMap(Accessibility.frame)

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let anchor = windowFrame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { $0.frame.contains(anchor) }) ?? content.displays.first else {
            throw CouchError("I can't find a display.")
        }
        let ownApps = content.applications.filter { $0.processID == getpid() }
        let isCovered = windowFrame.map { self.isCovered($0, pid: pid) } ?? !app.isActive
        let targetApps = content.applications.filter { $0.processID == pid }
        var isInFront = !isCovered
        let filter: SCContentFilter
        if isCovered, let app = targetApps.first {
            // Behind other windows, look at only this app's own.
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else if isCovered, let windowFrame, let hidden = try await hiddenWindow(of: pid, near: windowFrame) {
            filter = SCContentFilter(desktopIndependentWindow: hidden)
        } else {
            isInFront = true
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        }
        // A picture of one app is cropped to its windows, and small ones are worth enlarging.
        let area = isInFront ? display.frame : filter.contentRect
        let size = ImageSize.fitting(isInFront ? area.size : CGSize(width: area.width * 2, height: area.height * 2))
        guard area.width > 1, area.height > 1 else { throw CouchError("\(app.localizedName ?? "That app") has no open window.") }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw CouchError("The screenshot couldn't be read.")
        }
        let roots = [window, Accessibility.element(appElement, kAXMenuBarAttribute)].compactMap { $0 }
        return Observation(jpeg: jpeg, imageSize: CGSize(width: image.width, height: image.height), display: area,
                           appName: app.localizedName ?? "unknown", bundleID: app.bundleIdentifier, app: app,
                           windowTitle: window.flatMap { Accessibility.string($0, kAXTitleAttribute) } ?? "", isCovered: isCovered,
                           elements: controls(in: roots, visible: display.frame))
    }

    /// On another desktop, or behind a full screen app.
    private static func hiddenWindow(of pid: pid_t, near frame: CGRect) async throws -> SCWindow? {
        try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false).windows
            .filter { $0.owningApplication?.processID == pid && $0.frame.intersects(frame) }
            .min { abs($0.frame.width - frame.width) + abs($0.frame.height - frame.height) < abs($1.frame.width - frame.width) + abs($1.frame.height - frame.height) }
    }

    /// isActive isn't enough: an active app can still have its window behind others.
    private static func isCovered(_ frame: CGRect, pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 && (window[kCGWindowAlpha as String] as? Double ?? 1) > 0.1 {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let other = CGRect(dictionaryRepresentation: bounds) else { continue }
            let owner = window[kCGWindowOwnerPID as String] as? pid_t
            if owner == pid, other.intersects(frame) { return false }
            let overlap = other.intersection(frame)
            if owner != pid, owner != getpid(), overlap.width * overlap.height > 0.03 * frame.width * frame.height { return true }
        }
        return true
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

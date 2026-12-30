import AppKit
import SwiftUI

/// The second pointer. It only shows where Couchdive is working: clicks go straight through it.
@MainActor
final class GhostCursor {
    private var panel: NSPanel?
    /// Global coordinates with the origin at the top left, like CGEvent.
    private(set) var position: CGPoint?
    private static let tip = CGPoint(x: 9, y: 7)

    func move(to point: CGPoint, isBehind: Bool) {
        position = point
        let panel = panel ?? makePanel()
        self.panel = panel
        // Fainter while its window is behind the person's own.
        panel.alphaValue = isBehind ? 0.55 : 1
        let height = NSScreen.screens.first?.frame.height ?? 0
        panel.setFrameTopLeftPoint(NSPoint(x: point.x - Self.tip.x, y: height - point.y + Self.tip.y))
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 36, height: 36), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: GhostArrow())
        return panel
    }
}

struct GhostArrow: View {
    var body: some View {
        Path { path in
            path.addLines([CGPoint(x: 9, y: 7), CGPoint(x: 9, y: 26), CGPoint(x: 13.5, y: 21.8), CGPoint(x: 16.6, y: 28.6),
                           CGPoint(x: 19.8, y: 27.1), CGPoint(x: 16.8, y: 20.6), CGPoint(x: 23, y: 20.4)])
            path.closeSubpath()
        }
        .fill(.orange)
        .stroke(.white, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        .frame(width: 36, height: 36)
    }
}

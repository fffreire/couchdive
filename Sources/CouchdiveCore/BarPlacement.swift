import CoreGraphics

public enum ScreenEdge: String, Sendable { case left, right }

/// Where the bar goes. Rects use AppKit's coordinates, with the origin at the bottom left.
public enum BarPlacement {
    static let reach: CGFloat = 24
    static let margin: CGFloat = 8

    /// The side the bar was dropped on, or nil when it was dropped in the open.
    public static func edge(bar: CGRect, pointer: CGPoint, screen: CGRect) -> ScreenEdge? {
        let left = min(bar.minX, pointer.x) - screen.minX, right = screen.maxX - max(bar.maxX, pointer.x)
        guard min(left, right) < reach else { return nil }
        return left < right ? .left : .right
    }

    /// Sticks to its side, or stays centred on where it was, and never leaves the screen.
    public static func frame(size: CGSize, edge: ScreenEdge?, center: CGPoint, bottom: CGFloat, screen: CGRect) -> CGRect {
        var x = center.x - size.width / 2, y = bottom
        switch edge {
        case .left: x = screen.minX + margin; y = center.y - size.height / 2
        case .right: x = screen.maxX - margin - size.width; y = center.y - size.height / 2
        case nil: break
        }
        x = max(screen.minX + margin, min(x, screen.maxX - margin - size.width))
        y = max(screen.minY + margin, min(y, screen.maxY - margin - size.height))
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

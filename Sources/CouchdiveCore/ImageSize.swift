import CoreGraphics

/// The largest size the model reads without resizing it again, so its pixel coordinates match ours.
public enum ImageSize {
    static let maxEdge = 1568
    static let maxTokens = 1568

    public static func fitting(_ size: CGSize) -> CGSize {
        let longest = max(size.width, size.height)
        var edge = min(Int(longest), maxEdge)
        while edge > 1 {
            let scale = Double(edge) / longest
            let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
            if tiles(width) * 28 <= maxEdge, tiles(height) * 28 <= maxEdge, tiles(width) * tiles(height) <= maxTokens {
                return CGSize(width: width, height: height)
            }
            edge -= 1
        }
        return CGSize(width: 1, height: 1)
    }

    private static func tiles(_ pixels: Int) -> Int { (pixels + 27) / 28 }
}

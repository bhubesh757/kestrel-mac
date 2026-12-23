import CoreGraphics
import Foundation

/// The geometry of Kestrel's on-screen pointer. Coordinates have the origin top-left.
public enum CursorShape {
    public static let defaultScale: CGFloat = 0.65

    /// The arrow's 7 vertices in drawing order, scaled around the tip (which comes first).
    public static func points(tip: CGPoint, scale: CGFloat) -> [CGPoint] {
        let offsets: [(x: CGFloat, y: CGFloat)] = [
            (0, 0), (0, 20), (5, 15), (9, 23), (12.5, 21.5), (8.5, 14), (15, 14),
        ]
        return offsets.map { CGPoint(x: tip.x + $0.x * scale, y: tip.y + $0.y * scale) }
    }

    public static func glowRadius(scale: CGFloat) -> CGFloat {
        max(6, 16 * scale)
    }

    public static func strokeWidth(scale: CGFloat) -> CGFloat {
        max(1.0, 1.6 * scale)
    }
}

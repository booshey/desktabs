import CoreGraphics

/// A screen in AX coordinates (global, top-left origin of the primary display, y grows down).
public struct Display: Equatable, Sendable {
    public let id: UInt32
    public let frame: CGRect
    public let visibleFrame: CGRect

    public init(id: UInt32, frame: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public enum Displays {
    /// Cocoa (bottom-left origin, y up) → AX (top-left origin, y down).
    public static func axRect(fromCocoa r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func display(containing point: CGPoint, in displays: [Display]) -> Display? {
        displays.first { $0.frame.contains(point) }
    }

    /// The display with the largest overlap with the window.
    public static func display(for window: CGRect, in displays: [Display]) -> Display? {
        let scored = displays.map { d -> (Display, CGFloat) in
            let i = d.frame.intersection(window)
            return (d, i.isNull ? 0 : i.width * i.height)
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 else {
            return display(containing: CGPoint(x: window.midX, y: window.midY), in: displays)
        }
        return best.0
    }

    /// Nearest display entirely beyond `source`'s edge in a cardinal direction that overlaps it on the other axis.
    public static func adjacent(to source: Display, toward direction: Direction8, in displays: [Display]) -> Display? {
        guard direction.isCardinal else { return nil }
        let s = source.frame
        let candidates: [(Display, CGFloat)] = displays.compactMap { d in
            guard d != source else { return nil }
            let f = d.frame
            switch direction {
            case .left:
                guard f.maxX <= s.minX, f.maxY > s.minY, f.minY < s.maxY else { return nil }
                return (d, s.minX - f.maxX)
            case .right:
                guard f.minX >= s.maxX, f.maxY > s.minY, f.minY < s.maxY else { return nil }
                return (d, f.minX - s.maxX)
            case .up:
                guard f.maxY <= s.minY, f.maxX > s.minX, f.minX < s.maxX else { return nil }
                return (d, s.minY - f.maxY)
            case .down:
                guard f.minY >= s.maxY, f.maxX > s.minX, f.minX < s.maxX else { return nil }
                return (d, f.minY - s.maxY)
            default:
                return nil
            }
        }
        return candidates.min { $0.1 < $1.1 }?.0
    }
}

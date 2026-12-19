import AppKit

/// The DeskTabs menu-bar glyph: two floating tabs, the active one wider, above an outlined window.
/// A simplified version of the app icon in `Resources/AppIcon`.
enum MenuBarIcon {
    /// Draws the mark on an 18 × 18 grid with a top-left origin, so the context must be flipped.
    private static func drawMark(in rect: CGRect, color: NSColor) {
        let s = rect.width / 18
        func scaled(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: rect.minX + x * s, y: rect.minY + y * s, width: width * s, height: height * s)
        }
        color.set()

        // Inactive tab
        NSBezierPath(ovalIn: scaled(2, 1.5, 3.5, 3.5)).fill()

        // Active tab
        NSBezierPath(roundedRect: scaled(7, 1.5, 9, 3.5), xRadius: 1.75 * s, yRadius: 1.75 * s).fill()

        // Window
        let window = NSBezierPath(roundedRect: scaled(2.75, 7.25, 12.5, 8), xRadius: 2.25 * s, yRadius: 2.25 * s)
        window.lineWidth = 1.5 * s
        window.stroke()
    }

    /// Template image for the macOS menu bar, adapting automatically to Light & Dark Mode.
    static func glyph(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            drawMark(in: rect, color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "DeskTabs"
        return image
    }
}

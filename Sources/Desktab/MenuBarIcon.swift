import AppKit

/// The Desktab menu-bar glyph: a rounded desktop frame with floating browser tabs along the top.
enum MenuBarIcon {
    static func drawMark(in rect: CGRect, color: NSColor) {
        let s = rect.width / 18
        color.setStroke()
        color.setFill()

        // Outer desktop frame
        let outer = NSBezierPath(
            roundedRect: CGRect(x: rect.minX + 1.5 * s, y: rect.minY + 2.2 * s, width: 15 * s, height: 13.6 * s),
            xRadius: 2.8 * s,
            yRadius: 2.8 * s
        )
        outer.lineWidth = 1.45 * s
        outer.stroke()

        // Active tab pill on top-left inside frame
        let activeTab = NSBezierPath(
            roundedRect: CGRect(x: rect.minX + 3.4 * s, y: rect.minY + 11.4 * s, width: 5.4 * s, height: 2.5 * s),
            xRadius: 1.1 * s,
            yRadius: 1.1 * s
        )
        activeTab.fill()

        // Inactive tab pill on top-right inside frame
        color.withAlphaComponent(0.45 * color.alphaComponent).setFill()
        let secondTab = NSBezierPath(
            roundedRect: CGRect(x: rect.minX + 9.8 * s, y: rect.minY + 11.4 * s, width: 4.8 * s, height: 2.5 * s),
            xRadius: 1.1 * s,
            yRadius: 1.1 * s
        )
        secondTab.fill()

        // Inner window content card
        color.withAlphaComponent(0.28 * color.alphaComponent).setFill()
        let content = NSBezierPath(
            roundedRect: CGRect(x: rect.minX + 3.4 * s, y: rect.minY + 3.9 * s, width: 11.2 * s, height: 6.3 * s),
            xRadius: 1.2 * s,
            yRadius: 1.2 * s
        )
        content.fill()
    }

    /// Template image for the macOS menu bar, adapting automatically to Light & Dark Mode.
    static func glyph(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawMark(in: rect, color: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Desktab"
        return image
    }
}

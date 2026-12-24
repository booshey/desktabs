import CoreGraphics
import Foundation

/// Where the tab bar goes over a full-screen window, and which pointer positions show it. All in AX coordinates.
public enum EdgeReveal {
    /// How long the pointer rests at the edge before the bar shows, so passing to another display doesn't open it.
    public static let showDelay: TimeInterval = 0.1
    public static let hideDelay: TimeInterval = 0.3
    static let edgeDepth: CGFloat = 2
    static let margin: CGFloat = 8
    /// Room past the bar before leaving it counts.
    static let slack: CGFloat = 12
    /// The close, minimize and full-screen buttons, which macOS drops in below the menu bar.
    static let windowButtons = CGSize(width: 80, height: 52)

    /// `buttonsOnRight` is for windows laid out right to left, whose buttons are in the other corner.
    public static func barFrame(in display: CGRect, position: TabBarPosition, menuBarHeight: CGFloat,
                                buttonsOnRight: Bool) -> CGRect {
        let area = display.insetBy(dx: margin, dy: margin)
        let belowMenuBar = display.minY + menuBarHeight + margin
        let height = TabBarLayout.defaultBarHeight, width = TabBarLayout.defaultSidebarWidth
        switch position {
        case .top:
            let x = buttonsOnRight ? area.minX : area.minX + windowButtons.width
            return CGRect(x: x, y: belowMenuBar, width: area.width - windowButtons.width, height: height)
        case .bottom:
            return CGRect(x: area.minX, y: area.maxY - height, width: area.width, height: height)
        case .left, .right:
            let y = belowMenuBar + windowButtons.height
            return CGRect(x: position == .left ? area.minX : area.maxX - width, y: y, width: width, height: area.maxY - y)
        }
    }

    /// Whether the pointer is at the edge the bar comes in from.
    public static func opens(pointer: CGPoint, display: CGRect, position: TabBarPosition) -> Bool {
        guard display.contains(pointer) else { return false }
        return switch position {
        case .top: pointer.y - display.minY <= edgeDepth
        case .bottom: display.maxY - pointer.y <= edgeDepth
        case .left: pointer.x - display.minX <= edgeDepth
        case .right: display.maxX - pointer.x <= edgeDepth
        }
    }

    /// Whether the pointer is still on the bar, or between it and its edge.
    public static func keepsOpen(pointer: CGPoint, display: CGRect, position: TabBarPosition, barFrame: CGRect) -> Bool {
        guard display.contains(pointer) else { return false }
        return switch position {
        case .top: pointer.y <= barFrame.maxY + slack
        case .bottom: pointer.y >= barFrame.minY - slack
        case .left: pointer.x <= barFrame.maxX + slack
        case .right: pointer.x >= barFrame.minX - slack
        }
    }
}

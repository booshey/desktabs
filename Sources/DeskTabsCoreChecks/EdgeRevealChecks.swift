import CoreGraphics
import DeskTabsCore

func runEdgeRevealChecks() {
    let screen = CGRect(x: 1440, y: -100, width: 1920, height: 1080)
    func bar(_ p: TabBarPosition, buttonsOnRight: Bool = false) -> CGRect {
        EdgeReveal.barFrame(in: screen, position: p, menuBarHeight: 24, buttonsOnRight: buttonsOnRight)
    }
    func opens(_ x: CGFloat, _ y: CGFloat, _ p: TabBarPosition) -> Bool {
        EdgeReveal.opens(pointer: CGPoint(x: x, y: y), display: screen, position: p)
    }
    func stays(_ x: CGFloat, _ y: CGFloat, _ p: TabBarPosition) -> Bool {
        EdgeReveal.keepsOpen(pointer: CGPoint(x: x, y: y), display: screen, position: p, barFrame: bar(p))
    }

    for p in TabBarPosition.allCases {
        check(screen.contains(bar(p)), "\(p) bar fits on its display")
        check(bar(p).minY >= screen.minY + 24, "\(p) bar stays below the menu bar")
        check(stays(bar(p).midX, bar(p).midY, p), "\(p) bar stays open under the pointer")
        check(!opens(screen.midX, screen.midY, p), "the middle of the screen doesn't open the \(p) bar")
        check(!stays(screen.midX, screen.midY, p), "the middle of the screen closes the \(p) bar")
    }
    let buttons = CGRect(x: screen.minX, y: screen.minY + 24, width: 80, height: 52)
    check(!bar(.top).intersects(buttons), "top bar leaves the window buttons free")
    check(!bar(.left).intersects(buttons), "left bar leaves the window buttons free")
    let mirrored = buttons.offsetBy(dx: screen.width - buttons.width, dy: 0)
    for p in TabBarPosition.allCases {
        check(!bar(p, buttonsOnRight: true).intersects(mirrored), "\(p) bar leaves buttons on the right free")
        check(screen.contains(bar(p, buttonsOnRight: true)), "\(p) bar fits with buttons on the right")
    }

    check(opens(2000, -100, .top) && !opens(2000, -90, .top), "top bar opens only at the top edge")
    check(opens(2000, 979, .bottom) && !opens(2000, 970, .bottom), "bottom bar opens only at the bottom edge")
    check(opens(1440, 400, .left) && !opens(1450, 400, .left), "left bar opens only at the left edge")
    check(opens(3359, 400, .right) && !opens(3350, 400, .right), "right bar opens only at the right edge")
    check(!opens(1439, 400, .left), "a neighboring display's edge doesn't open the bar")
    check(!opens(2000, -101, .top), "a display above doesn't open the bar")
    check(stays(1500, -90, .top), "the menu bar and window buttons keep the top bar open")
    check(!stays(1430, -90, .top), "leaving for another display closes the bar")
}

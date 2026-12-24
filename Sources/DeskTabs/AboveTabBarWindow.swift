import AppKit

/// The tab bar floats above normal windows, so DeskTabs' own windows go above it while in use.
/// They drop back afterwards, so they don't cover the app or DeskTabs window the user switches to.
final class AboveTabBarWindow: NSWindow {
    /// macOS can show the window without making DeskTabs active, and then it doesn't become main.
    override func makeKeyAndOrderFront(_ sender: Any?) {
        raise()
        super.makeKeyAndOrderFront(sender)
    }

    override func becomeMain() {
        super.becomeMain()
        raise()
    }

    override func resignMain() {
        super.resignMain()
        level = .normal
    }

    private func raise() {
        // Otherwise macOS leaves a raised window out of Mission Control and window cycling.
        collectionBehavior = [.managed, .participatesInCycle]
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    }
}

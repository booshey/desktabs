import AppKit
import ApplicationServices

/// Focused window helpers and synthetic key-press fallback.
@MainActor
enum AppActions {
    static func isMinimized(_ window: AXUIElement) -> Bool {
        AX.value(window, kAXMinimizedAttribute) ?? false
    }

    static func focus(_ window: AXUIElement, of app: NSRunningApplication) {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        app.activate()
    }
}

enum KeyPress {
    /// Post a key down and up with `flags`.
    static func send(keyCode: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { return }
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
    }
}

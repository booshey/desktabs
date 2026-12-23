import ApplicationServices
import CoreGraphics
import DeskTabsCore
import Foundation

/// Read-only access to desktops (Spaces) through private window-server calls.
enum Spaces {
    @_silgen_name("CGSMainConnectionID") private static func mainConnection() -> Int32
    @_silgen_name("CGSCopyManagedDisplaySpaces") private static func managedDisplaySpaces(_ cid: Int32) -> Unmanaged<CFArray>
    @_silgen_name("CGSCopySpacesForWindows")
    private static func spacesForWindows(_ cid: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>
    @_silgen_name("_AXUIElementGetWindow")
    private static func windowID(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

    /// The window-server number of an AX window.
    static func windowNumber(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard windowID(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// The desktop showing on `display`.
    static func current(on display: CGDirectDisplayID) -> UInt64? {
        (currentEntry(on: display)?.space["ManagedSpaceID"] as? NSNumber)?.uint64Value
    }

    /// Every desktop on every display; empty when macOS doesn't say.
    static func all() -> Set<UInt64> {
        let displays = managedDisplaySpaces(mainConnection()).takeRetainedValue() as? [[String: Any]] ?? []
        let spaces = displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
        return Set(spaces.compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value })
    }

    /// The Spaces macOS made for full-screen windows.
    static func fullScreen() -> Set<UInt64> {
        let displays = managedDisplaySpaces(mainConnection()).takeRetainedValue() as? [[String: Any]] ?? []
        let spaces = displays.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
        return Set(spaces.filter { ($0["type"] as? NSNumber)?.intValue == fullScreenType }
            .compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value })
    }

    private static let fullScreenType = 4

    /// Identifies the desktop showing on `display` across restarts, unlike its number.
    static func storageKey(on display: CGDirectDisplayID) -> String? {
        guard let entry = currentEntry(on: display), let space = entry.space["uuid"] as? String else { return nil }
        return "\(entry.displayUUID)/\(space)"
    }

    private static func currentEntry(on display: CGDirectDisplayID) -> (displayUUID: String, space: [String: Any])? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let id = CFUUIDCreateString(nil, uuid) as String? else { return nil }
        let displays = managedDisplaySpaces(mainConnection()).takeRetainedValue() as? [[String: Any]] ?? []
        guard let index = SpaceEntries.index(forDisplay: id, in: displays.map { $0["Display Identifier"] as? String ?? "" }),
              let space = displays[index]["Current Space"] as? [String: Any] else { return nil }
        return (id, space)
    }

    /// The desktop a window is on; nil when it's minimized, hidden, or on several.
    static func space(of window: AXUIElement) -> UInt64? {
        var id: CGWindowID = 0
        guard windowID(window, &id) == .success, id != 0 else { return nil }
        return space(ofNumber: id)
    }

    /// The desktop a window (by window number) is on; nil when it is on none or several.
    static func space(ofNumber id: CGWindowID) -> UInt64? {
        let spaces = spacesForWindows(mainConnection(), 0x7, [id] as CFArray).takeRetainedValue() as? [NSNumber] ?? []
        return spaces.count == 1 ? spaces[0].uint64Value : nil
    }
}

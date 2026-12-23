import AppKit
import DeskTabsCore

@MainActor
enum ScreenModel {
    /// Read live rather than tracked from notifications, so it is right whichever of sleep and lock lands first.
    static func state() -> ScreenState {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count)
        return ScreenState(isLocked: session?["CGSSessionScreenIsLocked"] as? Bool ?? false,
                           displaysAsleep: ids.prefix(Int(count)).map { CGDisplayIsAsleep($0) != 0 })
    }

    /// The name macOS shows for a display, such as "Built-in Retina Display".
    static func name(of displayID: UInt32) -> String {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }?.localizedName ?? "Other Display"
    }

    /// All screens in AX coordinates.
    static func current() -> [Display] {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else { return [] }
        return screens.map { s in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return Display(id: id,
                           frame: Displays.axRect(fromCocoa: s.frame, primaryHeight: primaryHeight),
                           visibleFrame: Displays.axRect(fromCocoa: s.visibleFrame, primaryHeight: primaryHeight))
        }
    }
}

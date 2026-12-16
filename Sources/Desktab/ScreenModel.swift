import AppKit
import DesktabCore

@MainActor
enum ScreenModel {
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

import Foundation

/// Decides which Dock-swipe events (type 30) to drop so a DeskTabs swipe does not also switch macOS desktops or
/// open Mission Control: every event of a horizontal or vertical Dock swipe (not a pinch) whose began arrived while DeskTabs' swipe finger count was down, through its ended or
/// cancelled phase.
public struct DockSwipeGate: Sendable {
    public static let phaseBegan: Int64 = 1, phaseEnded: Int64 = 4, phaseCancelled: Int64 = 8
    public static let swallowTimeout: TimeInterval = 3

    private var swallowing = false
    private var last: TimeInterval = 0

    public init() {}

    public mutating func shouldDrop(isDockSwipe: Bool, isSwipe: Bool, phase: Int64, armed: Bool,
                                    now: TimeInterval) -> Bool {
        guard isDockSwipe else { return false }
        if swallowing, now - last > Self.swallowTimeout || phase == Self.phaseBegan { swallowing = false }
        if swallowing {
            last = now
            if phase == Self.phaseEnded || phase == Self.phaseCancelled { swallowing = false }
            return true
        }
        guard phase == Self.phaseBegan, isSwipe, armed else { return false }
        swallowing = true
        last = now
        return true
    }

    /// The tap was turned off (swipe off): forget any in-flight gesture.
    public mutating func tapDisabledByUser() { swallowing = false }
}

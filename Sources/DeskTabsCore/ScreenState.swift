/// Whether the desktop can be read right now. While the screen is locked or every display is asleep, macOS
/// doesn't report app windows reliably, so a window missing then hasn't been closed.
public struct ScreenState: Equatable, Sendable {
    public let isLocked: Bool
    /// One entry per attached display.
    public let displaysAsleep: [Bool]

    public init(isLocked: Bool, displaysAsleep: [Bool]) {
        self.isLocked = isLocked
        self.displaysAsleep = displaysAsleep
    }

    public var isUsable: Bool { !isLocked && displaysAsleep.contains(false) }
}

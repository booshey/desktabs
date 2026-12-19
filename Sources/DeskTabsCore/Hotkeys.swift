import Foundation

/// Key codes and CGEventFlags constants for DeskTabs shortcuts.
public enum Hotkeys {
    public static let control: UInt64 = 0x40000
    public static let option: UInt64 = 0x80000
    public static let shift: UInt64 = 0x20000
    public static let command: UInt64 = 0x100000
    public static let relevant = control | option | shift | command

    public static let left: Int64 = 123
    public static let right: Int64 = 124
    public static let down: Int64 = 125
    public static let up: Int64 = 126
    public static let returnKey: Int64 = 36
    public static let enterKey: Int64 = 76
    public static let spaceKey: Int64 = 49
    public static let escapeKey: Int64 = 53
    public static let backslashKey: Int64 = 42
    public static let leftBracketKey: Int64 = 33
    public static let rightBracketKey: Int64 = 30
    public static let zeroKey: Int64 = 29
    public static let tKey: Int64 = 17
    public static let kKey: Int64 = 40
    public static let nKey: Int64 = 45

    /// True when a recorded shortcut (key code and ⌃⌥⇧⌘ flags, raw) matches the pressed key.
    public static func matches(keyCode: Int64, flags: UInt64, shortcut: (keyCode: Int64, flags: UInt64)?) -> Bool {
        guard let shortcut else { return false }
        return keyCode == shortcut.keyCode && (flags & relevant) == shortcut.flags
    }
}

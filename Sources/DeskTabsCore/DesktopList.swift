import Foundation

/// Previous or next in a display's list of desktops.
public enum DesktopStep: Equatable, Sendable {
    case previous, next
}

/// One of DeskTabs' own desktops: a named set of tabs on a display.
public struct Desktop: Equatable, Sendable {
    public let id: Int
    public internal(set) var name: String
}

/// The desktops on one display, in order. There is always at least one.
public struct DesktopList: Equatable, Sendable {
    public static let maxNameLength = 40

    public private(set) var items: [Desktop]
    public private(set) var activeID: Int
    private var nextID: Int

    /// Restored lists start on the first desktop, because every window joins it after a restart.
    public init(names: [String] = []) {
        let usable = names.compactMap(Self.cleaned)
        items = (usable.isEmpty ? ["Desktop 1"] : usable).enumerated().map { Desktop(id: $0.offset, name: $0.element) }
        activeID = 0
        nextID = items.count
    }

    public var active: Desktop { items[index(of: activeID) ?? 0] }

    /// The first unused "Desktop N", counting on from the number of desktops.
    public var suggestedName: String {
        let taken = Set(items.map(\.name))
        var number = items.count + 1
        while taken.contains("Desktop \(number)") { number += 1 }
        return "Desktop \(number)"
    }

    public func contains(id: Int) -> Bool { index(of: id) != nil }

    /// Adds a desktop at the end without switching to it. A blank name becomes the suggested one.
    public mutating func add(name: String) -> Int {
        let id = nextID
        nextID += 1
        items.append(Desktop(id: id, name: Self.cleaned(name) ?? suggestedName))
        return id
    }

    @discardableResult
    public mutating func rename(id: Int, to name: String) -> Bool {
        guard let i = index(of: id), let name = Self.cleaned(name) else { return false }
        items[i].name = name
        return true
    }

    @discardableResult
    public mutating func select(id: Int) -> Bool {
        guard contains(id: id) else { return false }
        activeID = id
        return true
    }

    /// The desktop next to the active one, or nil at an end.
    public func neighbor(_ step: DesktopStep) -> Int? {
        guard let i = index(of: activeID) else { return nil }
        let target = step == .next ? i + 1 : i - 1
        return items.indices.contains(target) ? items[target].id : nil
    }

    /// Removes a desktop and returns the one its tabs should join: the next, or the previous for the last in order.
    public mutating func remove(id: Int) -> Int? {
        guard items.count > 1, let i = index(of: id) else { return nil }
        items.remove(at: i)
        let destination = items[min(i, items.count - 1)].id
        if activeID == id { activeID = destination }
        return destination
    }

    private func index(of id: Int) -> Int? { items.firstIndex { $0.id == id } }

    private static func cleaned(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxNameLength))
    }
}

/// Decides whether focus landing on a window from another desktop should bring that desktop up.
public enum DesktopFollow {
    public static let settleTime: TimeInterval = 0.5

    /// False when macOS only picked the window because the active one closed, or while an earlier switch settles.
    public static func shouldSwitch(stillFocused: Bool, previousActiveExists: Bool, sinceSwitch: TimeInterval) -> Bool {
        stillFocused && previousActiveExists && sinceSwitch >= settleTime
    }
}

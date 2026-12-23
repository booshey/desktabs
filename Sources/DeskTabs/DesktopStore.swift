import CoreGraphics
import DeskTabsCore
import Foundation

/// A Mission Control desktop on a display. DeskTabs keeps a separate list of its own desktops for each.
struct DesktopPlace: Hashable {
    let space: UInt64
    let display: UInt32
}

/// A desktop tabs can move to, on this display or another.
struct DesktopTarget: Equatable {
    let display: UInt32
    let desktop: Int
}

/// Everything the switcher, a tab's menu, or a shortcut can ask of a display's desktops.
enum DesktopCommand: Equatable {
    case select(Int)
    case step(DesktopStep)
    case create(name: String)
    case rename(Int, name: String)
    case delete(Int)
    case moveTab(windowID: UInt32, to: DesktopTarget)
    case moveAllTabs(to: DesktopTarget)
    case moveTabToNew(windowID: UInt32, name: String)
}

/// Holds every place's desktops and remembers their names between launches.
@MainActor
final class DesktopStore {
    private static let defaultsKey = "desktopNames"

    private struct Entry {
        var list: DesktopList
        /// Nil when macOS doesn't identify the place; its names then last until DeskTabs turns off.
        let storageKey: String?
    }

    private var entries: [DesktopPlace: Entry] = [:]

    /// The place's desktops, restored from saved names the first time it is seen.
    func list(at place: DesktopPlace) -> DesktopList { entry(at: place).list }

    func update(at place: DesktopPlace, _ change: (inout DesktopList) -> Void) {
        var entry = entry(at: place)
        let before = entry.list.items.map(\.name)
        change(&entry.list)
        entries[place] = entry
        let names = entry.list.items.map(\.name)
        guard names != before, let key = entry.storageKey else { return }
        var saved = Self.saved
        saved[key] = names
        UserDefaults.standard.set(saved, forKey: Self.defaultsKey)
    }

    /// Forgets which desktops exist now; saved names stay for next time.
    func reset() { entries = [:] }

    private func entry(at place: DesktopPlace) -> Entry {
        if let existing = entries[place] { return existing }
        let key = Spaces.current(on: place.display) == place.space ? Spaces.storageKey(on: place.display) : nil
        let entry = Entry(list: DesktopList(names: key.flatMap { Self.saved[$0] } ?? []), storageKey: key)
        entries[place] = entry
        return entry
    }

    private static var saved: [String: [String]] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
    }
}

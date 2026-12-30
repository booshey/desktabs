import Foundation

/// A window about to get a tab.
public struct ArrivingTab: Equatable, Sendable {
    public let windowID: UInt32
    public let app: String
    /// Stands for the window's title, so titles don't have to be stored. Empty when there is none.
    public let titleKey: String
    /// Its app just started or has no other tab here, so a new window may be an old one opened again.
    public let isAppReturning: Bool

    public init(windowID: UInt32, app: String, titleKey: String, isAppReturning: Bool) {
        self.windowID = windowID
        self.app = app
        self.titleKey = titleKey
        self.isAppReturning = isAppReturning
    }
}

/// A remembered tab, whose window may be gone for now.
public struct TabRecord: Codable, Equatable, Sendable {
    /// Nil once the login session that numbered the window is over.
    public internal(set) var windowID: UInt32?
    public let app: String
    public internal(set) var titleKey: String
    public let isPinned: Bool
    /// When the tab was first seen missing; nil while it is in the bar.
    public internal(set) var leftAt: TimeInterval?

    public init(windowID: UInt32, app: String, titleKey: String, isPinned: Bool) {
        self.windowID = windowID
        self.app = app
        self.titleKey = titleKey
        self.isPinned = isPinned
    }
}

/// The order and pins of one place's tabs, including tabs that left, so they can go back where they were.
public struct TabMemory: Equatable, Sendable {
    /// Tabs that left are forgotten beyond this many, longest gone first. At shutdown every open tab may leave before
    /// DeskTabs quits, so this has to be more than anyone keeps open.
    public static let maxMissing = 200
    /// How long after an app starts its windows may still be old ones opening again, with titles still loading.
    public static let reopeningTime: TimeInterval = 30

    public private(set) var records: [TabRecord]
    /// Windows whose title doesn't confirm the place they were given, and until when it still may.
    private var guesses: [UInt32: TimeInterval] = [:]

    public init(records: [TabRecord] = []) { self.records = records }

    /// Window numbers start over with each login session, so old ones would name the wrong windows.
    public mutating func forgetWindowIDs() {
        for i in records.indices { records[i].windowID = nil }
    }

    /// Windows to pass to `claim` again, with their titles as they are by then.
    public var guessedIDs: Set<UInt32> { Set(guesses.keys) }

    /// Keeps a tab where it is from now on, as when the user moved it there.
    public mutating func confirm(_ id: UInt32) { guesses[id] = nil }

    /// Takes in the tabs as they are now. Each missing tab stays behind the tab it followed.
    public mutating func update(_ tabs: [TabRecord], now: TimeInterval) {
        let present = Set(tabs.compactMap(\.windowID))
        guesses = guesses.filter { present.contains($0.key) }
        var result = tabs
        // A guessed place keeps the title it's known by, so the right window can still claim it.
        for i in result.indices {
            guard let id = result[i].windowID, guesses[id] != nil,
                  let known = records.first(where: { $0.windowID == id }) else { continue }
            result[i].titleKey = known.titleKey
        }
        var insertAt = 0
        for var record in records {
            if let id = record.windowID, present.contains(id) {
                insertAt = (result.firstIndex { $0.windowID == id } ?? result.count - 1) + 1
                continue
            }
            record.leftAt = record.leftAt ?? now
            result.insert(record, at: insertAt)
            insertAt += 1
        }
        let missing = result.indices.filter { result[$0].leftAt != nil }
            .sorted { (result[$0].leftAt ?? 0, $1) > (result[$1].leftAt ?? 0, $0) }
        for i in missing.dropFirst(Self.maxMissing).sorted(by: >) { result.remove(at: i) }
        records = result
    }

    /// Matches windows, given left to right, to remembered tabs and returns the ones that have a place to go to.
    /// Windows from `guessedIDs` are matched again, and returned if their place turned out to be another one.
    /// `living` are windows that still exist, whose places nothing else may take.
    public mutating func claim(_ windows: [ArrivingTab], living: Set<UInt32>, now: TimeInterval) -> Set<UInt32> {
        guesses = guesses.filter { $0.value > now }
        var places: [UInt32: Int] = [:]
        var guessed: [UInt32: Int] = [:]
        for window in windows {
            guard let i = records.firstIndex(where: { $0.windowID == window.windowID && $0.app == window.app }) else { continue }
            if guesses[window.windowID] == nil { places[window.windowID] = i } else { guessed[window.windowID] = i }
        }
        for i in guessed.values { records[i].windowID = nil }
        let open = windows.filter { places[$0.windowID] == nil && ($0.isAppReturning || guessed[$0.windowID] != nil) }

        func isFree(_ i: Int) -> Bool { records[i].windowID.map { !living.contains($0) && places[$0] == nil } ?? true }
        func give(_ i: Int, to window: ArrivingTab) {
            records[i].windowID = window.windowID
            places[window.windowID] = i
        }
        func claimRest(by key: (_ app: String, _ titleKey: String) -> [String]?) {
            let waiting = open.filter { places[$0.windowID] == nil }
            for (wanted, group) in Dictionary(grouping: waiting, by: { key($0.app, $0.titleKey) }) {
                guard let wanted else { continue }
                let free = records.indices.filter { isFree($0) && key(records[$0].app, records[$0].titleKey) == wanted }
                // The tabs that left last are the likeliest to be back; they return in the order they were in.
                let latest = free.sorted {
                    let a = records[$0].leftAt ?? .infinity, b = records[$1].leftAt ?? .infinity
                    return a != b ? a > b : $0 < $1
                }.prefix(group.count).sorted()
                for (i, window) in zip(latest, group) { give(i, to: window) }
            }
        }
        claimRest { app, title in title.isEmpty ? nil : [app, title] }
        let recognized = Set(places.keys)
        for window in open where places[window.windowID] == nil {
            if let i = guessed[window.windowID], isFree(i) { give(i, to: window) }
        }
        claimRest { app, _ in [app] }

        for window in open {
            let id = window.windowID
            guard !recognized.contains(id), let i = places[id],
                  records.indices.contains(where: { $0 != i && records[$0].app == window.app }) else { guesses[id] = nil; continue }
            guesses[id] = guesses[id] ?? now + Self.reopeningTime
        }
        var returned = Set(places.filter { guessed[$0.key] != $0.value }.keys)
        // A window whose guessed place went to another, with none left, was new after all.
        let extra = open.filter { places[$0.windowID] == nil && guessed[$0.windowID] != nil }
        for window in extra.sorted(by: { guessed[$0.windowID]! > guessed[$1.windowID]! }) {
            records.insert(TabRecord(windowID: window.windowID, app: window.app, titleKey: window.titleKey, isPinned: false),
                           at: guessed[window.windowID]! + 1)
            returned.insert(window.windowID)
        }
        return returned
    }

    /// Puts claimed windows into the strip where they were, pinned if they were pinned.
    public func restore(_ ids: Set<UInt32>, into strip: inout TabStrip) {
        let active = strip.activeID, split = strip.split
        for id in ids { strip.remove(id: id) }
        for (i, record) in records.enumerated() {
            guard let id = record.windowID, ids.contains(id), strip.index(of: id) == nil else { continue }
            let before = records[..<i].reversed().compactMap { $0.windowID.flatMap(strip.index(of:)) }.first
            let after = records[(i + 1)...].compactMap { $0.windowID.flatMap(strip.index(of:)) }.first
            strip.insert(id, at: before.map { $0 + 1 } ?? after ?? strip.items.count, isPinned: record.isPinned)
        }
        if let split, strip.split == nil { strip.setSplit(left: split.leftID, right: split.rightID, ratio: split.ratio) }
        if let active { strip.select(id: active) }
    }
}

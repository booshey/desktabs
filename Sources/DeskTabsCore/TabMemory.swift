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
    public let titleKey: String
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
    /// Tabs that left are forgotten beyond this many, longest gone first.
    public static let maxMissing = 40

    public private(set) var records: [TabRecord]

    public init(records: [TabRecord] = []) { self.records = records }

    /// Window numbers start over with each login session, so old ones would name the wrong windows.
    public mutating func forgetWindowIDs() {
        for i in records.indices { records[i].windowID = nil }
    }

    /// Takes in the tabs as they are now. Each missing tab stays behind the tab it followed.
    public mutating func update(_ tabs: [TabRecord], now: TimeInterval) {
        let present = Set(tabs.compactMap(\.windowID))
        var result = tabs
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

    /// Matches windows, given left to right, to remembered tabs and returns the ones that have a place to go back to.
    /// `living` are windows that still exist, whose places nothing else may take.
    public mutating func claim(_ windows: [ArrivingTab], living: Set<UInt32>) -> Set<UInt32> {
        var claimed: Set<UInt32> = []
        for window in windows where records.contains(where: { $0.windowID == window.windowID && $0.app == window.app }) {
            claimed.insert(window.windowID)
        }
        func claimRest(by key: (_ app: String, _ titleKey: String) -> [String]?) {
            let waiting = windows.filter { $0.isAppReturning && !claimed.contains($0.windowID) }
            for (wanted, group) in Dictionary(grouping: waiting, by: { key($0.app, $0.titleKey) }) {
                guard let wanted else { continue }
                let free = records.indices.filter { i in
                    let id = records[i].windowID
                    return key(records[i].app, records[i].titleKey) == wanted
                        && id.map { !living.contains($0) && !claimed.contains($0) } ?? true
                }
                // The tabs that left last are the likeliest to be back; they return in the order they were in.
                let latest = free.sorted {
                    let a = records[$0].leftAt ?? .infinity, b = records[$1].leftAt ?? .infinity
                    return a != b ? a > b : $0 < $1
                }.prefix(group.count).sorted()
                for (i, window) in zip(latest, group) {
                    records[i].windowID = window.windowID
                    claimed.insert(window.windowID)
                }
            }
        }
        claimRest { app, title in title.isEmpty ? nil : [app, title] }
        claimRest { app, _ in [app] }
        return claimed
    }

    /// Puts claimed windows into the strip where they were, pinned if they were pinned.
    public func restore(_ ids: Set<UInt32>, into strip: inout TabStrip) {
        for (i, record) in records.enumerated() {
            guard let id = record.windowID, ids.contains(id), strip.index(of: id) == nil else { continue }
            let before = records[..<i].reversed().compactMap { $0.windowID.flatMap(strip.index(of:)) }.first
            let after = records[(i + 1)...].compactMap { $0.windowID.flatMap(strip.index(of:)) }.first
            strip.insert(id, at: before.map { $0 + 1 } ?? after ?? strip.items.count, isPinned: record.isPinned)
        }
    }
}

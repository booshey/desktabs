import DeskTabsCore
import Foundation

private func tab(_ id: UInt32, _ app: String, _ title: String = "", pinned: Bool = false) -> TabRecord {
    TabRecord(windowID: id, app: app, titleKey: title, isPinned: pinned)
}

private func arriving(_ id: UInt32, _ app: String, _ title: String = "", returning: Bool = true) -> ArrivingTab {
    ArrivingTab(windowID: id, app: app, titleKey: title, isAppReturning: returning)
}

private func strip(_ ids: [UInt32], pinned: Set<UInt32> = []) -> TabStrip {
    var strip = TabStrip()
    for id in ids { strip.insert(id, at: strip.items.count, isPinned: pinned.contains(id)) }
    return strip
}

func runTabMemoryChecks() {
    let abc = [tab(1, "a"), tab(2, "b"), tab(3, "c")]

    // Pinned insertion
    var pins = strip([1, 2, 3], pinned: [1])
    pins.insert(4, at: 9, isPinned: true)
    checkEqual(pins.items.map(\.id), [1, 4, 2, 3], "a pinned tab goes no further than the pinned section")
    check(pins.isPinned(4), "a tab can arrive pinned")
    checkEqual(pins.activeID, 1, "arriving pinned keeps the active tab")

    // A tab that leaves and comes back
    var memory = TabMemory()
    memory.update(abc, now: 0)
    memory.update([abc[0], abc[2]], now: 1)
    checkEqual(memory.records.map(\.windowID), [1, 2, 3], "a missing tab keeps its place")
    var bar = strip([1, 3])
    bar.select(id: 3)
    checkEqual(memory.claim([arriving(2, "b")], living: [1, 3]), [2], "the same window is recognized")
    memory.restore([2], into: &bar)
    checkEqual(bar.items.map(\.id), [1, 2, 3], "a returning tab goes back between its neighbours")
    checkEqual(bar.activeID, 3, "returning doesn't change the active tab")

    // Reordered while it was away
    memory.update([abc[2], abc[0]], now: 2)
    checkEqual(memory.records.map(\.windowID), [3, 1, 2], "a missing tab stays behind the tab it followed")
    var first = TabMemory()
    first.update(abc, now: 0)
    first.update([abc[1], abc[2]], now: 1)
    bar = strip([2, 3])
    first.restore([1], into: &bar)
    checkEqual(bar.items.map(\.id), [1, 2, 3], "the first tab comes back first")

    // Pins
    var pinned = TabMemory()
    pinned.update([tab(1, "a", pinned: true), tab(2, "b", pinned: true), tab(3, "c")], now: 0)
    bar = strip([2, 3], pinned: [2])
    pinned.restore([1], into: &bar)
    checkEqual(bar.items.map(\.id), [1, 2, 3], "a pinned tab goes back to its place among pins")
    checkEqual(bar.pinnedIDs, [1, 2], "a returning tab is pinned again")

    // The app made a new window when it came back
    var reopened = TabMemory()
    reopened.update(abc, now: 0)
    checkEqual(reopened.claim([arriving(9, "b", returning: false)], living: [1, 3]), [],
               "another new window of an app doesn't take an old tab's place")
    checkEqual(reopened.claim([arriving(9, "b")], living: [1, 2, 3]), [], "a window that still exists keeps its place")
    checkEqual(reopened.claim([arriving(9, "b")], living: [1, 3]), [9], "a reopened app takes its old place")
    bar = strip([1, 3])
    reopened.restore([9], into: &bar)
    checkEqual(bar.items.map(\.id), [1, 9, 3], "the new window goes where the old one was")

    // DeskTabs restarts: same window numbers, any arrival order
    var restarted = TabMemory(records: [tab(3, "x", pinned: true), tab(1, "x"), tab(2, "x")])
    var fresh = TabStrip()
    let ids = restarted.claim([arriving(1, "x"), arriving(2, "x"), arriving(3, "x")], living: [])
    restarted.restore(ids, into: &fresh)
    checkEqual(fresh.items.map(\.id), [3, 1, 2], "order survives a restart of DeskTabs")
    checkEqual(fresh.pinnedIDs, [3], "pins survive a restart of DeskTabs")

    // The Mac restarts: window numbers start over
    var rebooted = TabMemory(records: [tab(3, "x", "mail", pinned: true), tab(1, "y", "notes"), tab(2, "x", "news")])
    rebooted.forgetWindowIDs()
    fresh = TabStrip()
    let matched = rebooted.claim([arriving(1, "x", "news"), arriving(2, "x", "mail"), arriving(3, "y", "other")], living: [])
    checkEqual(matched, [1, 2, 3], "windows are recognized by title, then by app")
    rebooted.restore(matched, into: &fresh)
    checkEqual(fresh.items.map(\.id), [2, 3, 1], "order survives a restart of the Mac")
    checkEqual(fresh.pinnedIDs, [2], "pins survive a restart of the Mac")

    // Several old windows of one app
    var many = TabMemory()
    many.update([tab(1, "s", pinned: true), tab(2, "s"), tab(3, "s")], now: 0)
    many.update([tab(2, "s"), tab(3, "s")], now: 1)
    many.update([], now: 2)
    checkEqual(many.claim([arriving(8, "s"), arriving(9, "s")], living: []), [8, 9], "both windows are recognized")
    checkEqual(many.records.map(\.windowID), [1, 8, 9], "windows that closed last come back first, in order")

    // Limit
    var full = TabMemory()
    for id in 1...60 { full.update([tab(UInt32(id), "s")], now: Double(id)) }
    full.update([], now: 61)
    checkEqual(full.records.count, TabMemory.maxMissing, "old missing tabs are forgotten")
    checkEqual(Set(full.records.compactMap(\.windowID)), Set(21...60), "the longest gone are forgotten first")
    var together = TabMemory()
    together.update((1...50).map { tab($0, "s") }, now: 0)
    together.update([], now: 1)
    checkEqual(together.records.count, TabMemory.maxMissing, "the limit holds for tabs that left together")

    let data = try? JSONEncoder().encode(many.records)
    checkEqual(data.flatMap { try? JSONDecoder().decode([TabRecord].self, from: $0) }, many.records, "records survive saving")
}

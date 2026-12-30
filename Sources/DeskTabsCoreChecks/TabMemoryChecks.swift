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

private func arrive(_ windows: [ArrivingTab], living: Set<UInt32>, now: Double, in memory: inout TabMemory, _ strip: inout TabStrip) {
    let returned = memory.claim(windows, living: living, now: now)
    memory.restore(returned, into: &strip)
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
    checkEqual(memory.claim([arriving(2, "b")], living: [1, 3], now: 0), [2], "the same window is recognized")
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
    checkEqual(reopened.claim([arriving(9, "b", returning: false)], living: [1, 3], now: 0), [],
               "another new window of an app doesn't take an old tab's place")
    checkEqual(reopened.claim([arriving(9, "b")], living: [1, 2, 3], now: 0), [], "a window that still exists keeps its place")
    checkEqual(reopened.claim([arriving(9, "b")], living: [1, 3], now: 0), [9], "a reopened app takes its old place")
    bar = strip([1, 3])
    reopened.restore([9], into: &bar)
    checkEqual(bar.items.map(\.id), [1, 9, 3], "the new window goes where the old one was")

    // DeskTabs restarts: same window numbers, any arrival order
    var restarted = TabMemory(records: [tab(3, "x", pinned: true), tab(1, "x"), tab(2, "x")])
    var fresh = TabStrip()
    let ids = restarted.claim([arriving(1, "x"), arriving(2, "x"), arriving(3, "x")], living: [], now: 0)
    restarted.restore(ids, into: &fresh)
    checkEqual(fresh.items.map(\.id), [3, 1, 2], "order survives a restart of DeskTabs")
    checkEqual(fresh.pinnedIDs, [3], "pins survive a restart of DeskTabs")

    // The Mac restarts: window numbers start over
    var rebooted = TabMemory(records: [tab(3, "x", "mail", pinned: true), tab(1, "y", "notes"), tab(2, "x", "news")])
    rebooted.forgetWindowIDs()
    fresh = TabStrip()
    let matched = rebooted.claim([arriving(1, "x", "news"), arriving(2, "x", "mail"), arriving(3, "y", "other")], living: [], now: 0)
    checkEqual(matched, [1, 2, 3], "windows are recognized by title, then by app")
    rebooted.restore(matched, into: &fresh)
    checkEqual(fresh.items.map(\.id), [2, 3, 1], "order survives a restart of the Mac")
    checkEqual(fresh.pinnedIDs, [2], "pins survive a restart of the Mac")

    // Several old windows of one app
    var many = TabMemory()
    many.update([tab(1, "s", pinned: true), tab(2, "s"), tab(3, "s")], now: 0)
    many.update([tab(2, "s"), tab(3, "s")], now: 1)
    many.update([], now: 2)
    checkEqual(many.claim([arriving(8, "s"), arriving(9, "s")], living: [], now: 0), [8, 9], "both windows are recognized")
    checkEqual(many.records.map(\.windowID), [1, 8, 9], "windows that closed last come back first, in order")

    // One at a time after a Mac restart, before the title has loaded
    var early = TabMemory(records: [tab(1, "x", "mail", pinned: true), tab(2, "x", "news")])
    early.forgetWindowIDs()
    bar = TabStrip()
    arrive([arriving(7, "x")], living: [7], now: 0, in: &early, &bar)
    early.update([tab(7, "x", "news", pinned: true)], now: 1)
    arrive([arriving(7, "x", "news"), arriving(8, "x", "mail")], living: [7, 8], now: 0, in: &early, &bar)
    checkEqual(bar.items.map(\.id), [8, 7], "a window whose title loads late still goes to its own place")
    checkEqual(bar.pinnedIDs, [8], "a pin goes to the window that had it, not the first to open")

    checkEqual(early.guessedIDs, [], "windows recognized by title are settled")

    // The guess is corrected before the right window shows up, and the active tab and split stay
    early = TabMemory(records: [tab(1, "x", "mail", pinned: true), tab(2, "y"), tab(3, "x", "news"), tab(4, "z")])
    early.forgetWindowIDs()
    bar = TabStrip()
    arrive([arriving(6, "y"), arriving(7, "x"), arriving(9, "z")], living: [], now: 0, in: &early, &bar)
    checkEqual(bar.items.map(\.id), [7, 6, 9], "a window without a title gets its app's first place for now")
    checkEqual(early.guessedIDs, [7], "only a window whose app has other places is a guess")
    bar.setSplit(left: 7, right: 6)
    bar.select(id: 7)
    let moved = early.claim([arriving(7, "x", "news", returning: false)], living: [6, 7, 9], now: 5)
    checkEqual(moved, [7], "a guess is corrected once the title loads")
    early.restore(moved, into: &bar)
    checkEqual(bar.pinnedIDs, [], "a corrected window gives up the pin")
    checkEqual(bar.activeID, 7, "a corrected window stays active")
    checkEqual(bar.split?.leftID, 7, "a corrected window stays in its split")

    // More windows than places
    early = TabMemory(records: [tab(1, "x", "mail", pinned: true), tab(2, "x", "news")])
    early.forgetWindowIDs()
    bar = TabStrip()
    arrive([arriving(7, "x")], living: [7], now: 0, in: &early, &bar)
    arrive([arriving(7, "x"), arriving(8, "x", "mail"), arriving(9, "x", "news")], living: [7, 8, 9], now: 1, in: &early, &bar)
    checkEqual(bar.items.map(\.id), [8, 7, 9], "a window that was new after all makes room")
    checkEqual(bar.pinnedIDs, [8], "a window that was new after all isn't pinned")

    // A guess ends when time is up or the user moves the tab
    for ending in ["time", "user"] {
        early = TabMemory(records: [tab(1, "x", "mail", pinned: true), tab(2, "x", "news")])
        early.forgetWindowIDs()
        _ = early.claim([arriving(7, "x")], living: [7], now: 0)
        if ending == "user" { early.confirm(7) }
        checkEqual(early.claim([arriving(7, "x", "news")], living: [7], now: ending == "time" ? 31 : 1), [7],
                   "a settled window keeps its place (\(ending))")
        checkEqual(early.records.map(\.windowID), [7, nil], "a settled window isn't matched again (\(ending))")
    }

    // A guessed window that left and came back
    early = TabMemory(records: [tab(1, "x", "mail", pinned: true), tab(2, "x", "news")])
    early.forgetWindowIDs()
    _ = early.claim([arriving(7, "x")], living: [7], now: 0)
    early.confirm(7)
    checkEqual(early.claim([arriving(7, "x")], living: [7], now: 1), [7], "a guessed window that left can come back")

    // Limit
    var full = TabMemory()
    let count = TabMemory.maxMissing + 20
    for id in 1...count { full.update([tab(UInt32(id), "s")], now: Double(id)) }
    full.update([], now: Double(count + 1))
    checkEqual(full.records.count, TabMemory.maxMissing, "old missing tabs are forgotten")
    checkEqual(Set(full.records.compactMap(\.windowID)), Set(21...UInt32(count)), "the longest gone are forgotten first")
    var together = TabMemory()
    let open = (1...45).map { tab($0, "s", pinned: $0 <= 3) }
    for closed in 0...45 { together.update(Array(open.dropFirst(closed)), now: Double(closed)) }
    checkEqual(together.records.filter(\.isPinned).count, 3, "pins survive when 45 tabs close one by one at shutdown")

    let data = try? JSONEncoder().encode(many.records)
    checkEqual(data.flatMap { try? JSONDecoder().decode([TabRecord].self, from: $0) }, many.records, "records survive saving")
}

import CoreGraphics
import DeskTabsCore

func runDesktopListChecks() {
    var l = DesktopList()
    checkEqual(l.items.map(\.name), ["Desktop 1"], "starts with one desktop")
    checkEqual(l.remove(id: l.activeID), nil, "the last desktop can't be removed")
    let work = l.activeID
    let personal = l.add(name: "  Personal ")
    checkEqual(l.items.last?.name, "Personal", "names are trimmed")
    checkEqual(l.activeID, work, "adding doesn't switch")
    let third = l.add(name: "   ")
    checkEqual(l.items.last?.name, "Desktop 3", "a blank name uses the suggestion")
    check(l.rename(id: third, to: String(repeating: "a", count: 60)), "rename works")
    checkEqual(l.items.last?.name.count, 40, "names are capped at 40")
    check(!l.rename(id: third, to: " "), "a blank rename is ignored")
    checkEqual(l.neighbor(.previous), nil, "stops at the first desktop")
    checkEqual(l.neighbor(.next), personal, "next desktop")
    _ = l.select(id: personal)
    checkEqual(l.remove(id: personal), third, "tabs go to the next desktop")
    checkEqual(l.activeID, third, "removing the active desktop shows the destination")
    checkEqual(l.remove(id: third), work, "removing the last in order goes to the previous one")
    check(l.add(name: "New") != third, "IDs are never reused")
    checkEqual(DesktopList(names: ["Work", "Home"]).active.name, "Work", "restored lists start on the first desktop")
}

func runAbsorbChecks() {
    var a = TabStrip()
    for id: UInt32 in [1, 2] { a.insert(id, at: a.items.count) }
    var b = TabStrip()
    for id: UInt32 in [3, 4, 5] { b.insert(id, at: b.items.count) }
    b.togglePin(id: 3)
    b.setSplit(left: 4, right: 5)
    b.select(id: 5)
    var merged = a
    merged.absorb(b)
    checkEqual(merged.items.map(\.id), [3, 1, 2, 4, 5], "absorbed pins join the pins, the rest go last")
    checkEqual(merged.activeID, a.activeID, "the active tab stays")
    checkEqual(merged.split, b.split, "a split survives when the destination has none")
    var own = a
    own.setSplit(left: 1, right: 2)
    own.absorb(b)
    checkEqual(own.split, SplitPair(leftID: 1, rightID: 2), "the destination's own split wins")
    var empty = TabStrip()
    empty.absorb(b)
    checkEqual(empty.activeID, 5, "an empty strip takes the other's active tab")
}

func runParkingChecks() {
    func screen(_ id: UInt32, _ x: CGFloat) -> Display {
        let f = CGRect(x: x, y: 0, width: 1000, height: 800)
        return Display(id: id, frame: f, visibleFrame: f)
    }
    let size = CGSize(width: 600, height: 500), left = screen(1, 0), right = screen(2, 1000)
    checkEqual(TabBarLayout.parkedOrigin(for: size, on: left, among: [left]), CGPoint(x: 999, y: 799), "parks bottom right")
    checkEqual(TabBarLayout.parkedOrigin(for: size, on: left, among: [left, right]), CGPoint(x: -599, y: 799),
               "parks bottom left when a display is on the right")
    let shorterRight = Display(id: 3, frame: CGRect(x: 1000, y: 0, width: 1000, height: 790),
                               visibleFrame: CGRect(x: 1000, y: 0, width: 1000, height: 790))
    checkEqual(TabBarLayout.parkedOrigin(for: size, on: left, among: [left, shorterRight]).x, -599,
               "allows for the title bar macOS keeps on screen when picking a corner")
    let parked = CGRect(origin: CGPoint(x: 999, y: 799), size: size)
    check(TabBarLayout.needsRescue(parked, displays: [left]), "a window left parked by a crash gets rescued")
    func decide(existing: Set<UInt64>) -> WindowRehome.Decision {
        WindowRehome.decide(frame: parked, space: 9, groupSpace: 1, groupDisplay: 1, arriving: false,
                            parkedAmong: existing, displays: [left, right])
    }
    checkEqual(decide(existing: [1, 9]), .stay, "a parked window keeps its desktop when macOS counts it on a neighbor")
    checkEqual(decide(existing: [9]), .resync, "a parked window rejoins when its Mission Control desktop is removed")
    checkEqual(decide(existing: []), .stay, "a parked window stays when the desktops can't be read")
    check(TabBarLayout.isParked(CGRect(x: 999, y: 768, width: 600, height: 500), at: CGPoint(x: 999, y: 799)),
          "macOS keeping the title bar on screen still counts as parked")
    check(!TabBarLayout.isParked(CGRect(x: 200, y: 768, width: 600, height: 500), at: CGPoint(x: 999, y: 799)),
          "a window that moved itself back is not parked")
}

func runDesktopFollowChecks() {
    func outcome(focused: Bool = true, activeExists: Bool = true, sinceSwitch: Double = 5,
                 launching: Bool = false, waited: Double = 0.15) -> DesktopFollow.Outcome {
        DesktopFollow.decide(stillFocused: focused, previousActiveExists: activeExists, sinceSwitch: sinceSwitch,
                             launchPending: launching, waited: waited)
    }
    checkEqual(outcome(), .follow, "follows a window the user picked")
    checkEqual(outcome(activeExists: false), .takeBack, "stays when the active window just closed")
    checkEqual(outcome(focused: false), .ignore, "ignores focus that moved on")
    checkEqual(outcome(sinceSwitch: 0.2), .takeBack, "takes back focus settling after a switch")
    checkEqual(outcome(sinceSwitch: 0.5), .follow, "follows again after half a second")
    checkEqual(outcome(launching: true), .wait, "waits for a new window opened from this desktop")
    checkEqual(outcome(launching: true, waited: 2), .follow, "goes to the app's window when no new one appears")
    checkEqual(outcome(focused: false, launching: true), .ignore, "stops waiting once the new window has focus")
}

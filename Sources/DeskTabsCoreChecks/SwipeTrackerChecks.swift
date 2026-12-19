import CoreGraphics
import DeskTabsCore
import Foundation

func runSwipeTrackerChecks() {
    func f(_ n: Int, _ x: CGFloat, _ y: CGFloat, _ t: TimeInterval) -> TouchFrame { TouchFrame(fingers: n, x: x, y: y, time: t) }
    var t = SwipeTracker()
    checkEqual(t.feed(f(4, 100, 100, 0)), [.touchedDown], "landing arms tracker"); check(t.isArmed && !t.isSwiping, "armed")
    checkEqual(t.feed(f(4, 105, 100, 0.01)), [], "under start distance")
    checkEqual(t.feed(f(4, 115, 101, 0.02)), [.began, .moved(dx: 15)], "begins with travel so far")
    check(t.isSwiping && t.isArmed, "still armed while swiping")
    checkEqual(t.feed(f(4, 125, 101, 0.03)), [.moved(dx: 10)], "then deltas")
    let end = t.feed(f(3, 125, 101, 0.04))
    if case .ended(let v) = end.first { check(v > 500, "ends with rightward velocity (\(v))") } else { check(false, "ended on lift") }
    check(!t.isSwiping && !t.isArmed, "idle after ending")
    checkEqual(t.feed(f(4, 300, 101, 0.05)), [], "back to four fingers does not restart")
    checkEqual(t.feed(f(0, 0, 0, 0.06)), [], "all lifted")
    checkEqual(t.feed(f(4, 100, 100, 1)), [.touchedDown], "armed again")
    checkEqual(t.feed(f(4, 80, 100, 1.01)), [.began, .moved(dx: -20)], "leftward")
    checkEqual(t.reset(), [.cancelled], "reset cancels swipe")

    var v = SwipeTracker()
    _ = v.feed(f(4, 100, 100, 0))
    checkEqual(v.feed(f(4, 102, 120, 0.01)), [.lifted], "vertical first is rejected")
    check(!v.isArmed, "not armed once rejected")

    var three = SwipeTracker(fingers: 3)
    checkEqual(three.feed(f(3, 100, 100, 0)), [.touchedDown], "three-finger mode arms")
    checkEqual(three.feed(f(3, 120, 100, 0.01)), [.began, .moved(dx: 20)], "three-finger mode swipes")

    var zero = SwipeTracker(fingers: 0)
    checkEqual(zero.feed(f(4, 100, 100, 0.01)) + zero.feed(f(4, 160, 100, 0.02)), [], "zero finger count never swipes")
}

func runDockSwipeGateChecks() {
    func run(_ g: inout DockSwipeGate, _ phases: [Int64], armed: Bool = true, horizontal: Bool = true,
             from t: TimeInterval = 0) -> [Bool] {
        phases.enumerated().map { i, phase in
            g.shouldDrop(isDockSwipe: true, horizontal: horizontal, phase: phase, armed: armed, now: t + Double(i) * 0.01)
        }
    }
    var g = DockSwipeGate()
    checkEqual(run(&g, [1, 2, 2, 4]), [true, true, true, true], "armed horizontal dropped through ended")
    checkEqual(run(&g, [1, 2], armed: false, from: 1), [false, false], "next gesture judged afresh")
    g = DockSwipeGate()
    checkEqual(run(&g, [1, 2, 4], horizontal: false), [false, false, false], "vertical passes through")
    g = DockSwipeGate()
    _ = run(&g, [1, 2])
    checkEqual(g.shouldDrop(isDockSwipe: true, horizontal: true, phase: 2, armed: false, now: 6), false,
               "valve lets go after 3 s of silence")
    g = DockSwipeGate()
    _ = run(&g, [1, 2]); g.tapDisabledByUser()
    checkEqual(run(&g, [1], armed: false, from: 0.5), [false], "turning tap off forgets swallowed gesture")
}

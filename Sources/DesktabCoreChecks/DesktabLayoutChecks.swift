import CoreGraphics
import DesktabCore

func runDesktabLayoutChecks() {
    // TabStrip lifecycle: adopt, insert, select, step, 1-9, swap, move, remove
    var strip = TabStrip()
    let adopted = TabStrip.adopt([
        (id: 30, frame: CGRect(x: 900, y: 0, width: 400, height: 400)),
        (id: 10, frame: CGRect(x: 100, y: 0, width: 400, height: 400)),
        (id: 20, frame: CGRect(x: 500, y: 0, width: 400, height: 400)),
    ])
    checkEqual(adopted, [10, 20, 30], "adopt orders windows left to right")
    for id in adopted { strip.insert(id, at: strip.items.count) }
    checkEqual(strip.activeID, 10, "first inserted tab becomes active")

    strip.insert(40)
    checkEqual(strip.items.map(\.id), [10, 40, 20, 30], "new window inserts right after active tab")

    checkEqual(strip.step(toward: .left), nil, "step left at start is nil")
    checkEqual(strip.step(toward: .right), 40, "step right selects next tab")
    checkEqual(strip.activeID, 40, "activeID tracks stepped tab")

    checkEqual(strip.selectNumber(3), 20, "selectNumber(3) picks 3rd tab")
    checkEqual(strip.selectNumber(9), 30, "selectNumber(9) picks last tab even with fewer than 9 tabs")
    checkEqual(strip.selectNumber(7), nil, "selectNumber(7) is nil when only 4 tabs exist")

    strip.select(id: 40)
    check(strip.swap(id: 40, toward: .right), "swap right succeeds")
    checkEqual(strip.items.map(\.id), [10, 20, 40, 30], "swap updates order")
    checkEqual(strip.activeID, 40, "activeID follows swapped tab")
    check(strip.move(id: 30, toIndex: 0), "move last tab to front succeeds")
    checkEqual(strip.items.map(\.id), [30, 10, 20, 40], "move reorders strip")
    checkEqual(strip.activeID, 40, "activeID stays on 40 after moving another tab")

    let neighbours = strip.neighbours(of: 10)
    checkEqual(neighbours, TabNeighbours(left: 30, right: 20), "neighbours reports left and right tabs")
    check(strip.remove(id: 10), "remove succeeds")
    checkEqual(strip.returnIndex(neighbours!), 1, "unminimized tab returns right of its left neighbour")

    // TabBarLayout.split: Liquid Glass parent frame with padded inner windows and floating tab strip
    let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let topSplit = TabBarLayout.split(visibleFrame: visible, position: .top, barHeight: 42,
                                      outerMargin: 6, contentPadding: 7, hasWindows: true)
    let expectedParent = CGRect(x: 6, y: 31, width: 1428, height: 863)
    checkEqual(topSplit.parentFrame, expectedParent, "top split insets parent frame by outerMargin")
    checkEqual(topSplit.barFrame, CGRect(x: 6, y: 31, width: 1428, height: 42), "top bar sits inside top of parent frame")
    checkEqual(topSplit.contentFrame, CGRect(x: 13, y: 73, width: 1414, height: 814), "window content sits padded inside parent frame")

    let bottomSplit = TabBarLayout.split(visibleFrame: visible, position: .bottom, barHeight: 42,
                                         outerMargin: 6, contentPadding: 7, hasWindows: true)
    checkEqual(bottomSplit.parentFrame, expectedParent, "bottom split uses same parent frame")
    checkEqual(bottomSplit.contentFrame, CGRect(x: 13, y: 38, width: 1414, height: 814), "window content sits padded above bottom bar")
    checkEqual(bottomSplit.barFrame, CGRect(x: 6, y: 852, width: 1428, height: 42), "bottom bar sits inside bottom of parent frame")

    let emptySplit = TabBarLayout.split(visibleFrame: visible, position: .top, barHeight: 42, hasWindows: false)
    check(emptySplit.parentFrame == nil && emptySplit.barFrame == nil, "empty desktop hides parent frame and bar")

    // TabBarLayout.compute: left-aligned tabs, shrinking then scrolling on overflow
    let barFrame = topSplit.barFrame!
    let three = TabBarLayout.compute(ids: [1, 2, 3], in: barFrame, position: .top)
    check(!three.scrolls, "3 tabs fit without scrolling")
    checkEqual(three.panelFrame, barFrame, "panel spans full barFrame")
    checkEqual(three.tabFrames[0].frame.minX, TabBarLayout.horizontalInset, "first tab is left-aligned")
    checkEqual(three.tabFrames[0].frame.width, TabBarLayout.idealTabWidth, "3 tabs use idealTabWidth")

    // Drag dropIndex & reorderedFrames
    checkEqual(TabBarLayout.dropIndex(forMidX: three.tabFrames[2].frame.midX + 10, restingFrames: three.tabFrames, draggingID: 1),
               2, "dragging first tab past last midpoint targets index 2")
    let reordered = TabBarLayout.reorderedFrames(from: three.tabFrames, draggingID: 1, targetIndex: 2)
    checkEqual(reordered.map(\.id), [2, 3, 1], "reorderedFrames shifts remaining tabs left")

    // Preview card placement & aspect-preserving image size
    let card = TabBarLayout.previewCardFrame(anchorRect: CGRect(x: 10, y: 31, width: 120, height: 30),
                                             cardSize: CGSize(width: 300, height: 220),
                                             barPosition: .top, barFrame: barFrame, visibleFrame: visible)
    checkEqual(card.minX, 12, "preview card clamps to left margin")
    checkEqual(card.minY, barFrame.maxY + 10, "top bar places preview card below bar")
    let img = TabBarLayout.previewImageSize(windowSize: CGSize(width: 1440, height: 900),
                                            maxSize: CGSize(width: 340, height: 220))
    checkEqual(img, CGSize(width: 340, height: 213), "preview image preserves aspect ratio")

    let many = TabBarLayout.compute(ids: Array(1...25).map(UInt32.init), in: barFrame, position: .top)
    check(many.scrolls, "25 tabs enable horizontal scrolling")
    check(many.tabFrames.allSatisfy { $0.frame.width == TabBarLayout.minTabWidth }, "overflowing tabs clamp to minTabWidth")

    // Rescue & fitOnScreen
    let d1 = Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: visible)
    check(TabBarLayout.needsRescue(CGRect(x: 5000, y: 100, width: 800, height: 600), displays: [d1]), "offscreen frame needs rescue")
    check(!TabBarLayout.needsRescue(CGRect(x: 100, y: 100, width: 800, height: 600), displays: [d1]), "onscreen frame does not need rescue")
    let fitted = TabBarLayout.fitOnScreen(CGRect(x: 1200, y: 800, width: 600, height: 400), in: visible)
    check(visible.contains(fitted), "fitOnScreen brings rect fully inside visibleFrame")

    // TabHotkeys: ⌃←/→, super + arrows, shift+arrows, 1-9
    let sup = Hotkeys.control | Hotkeys.option
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.left, flags: sup, superKey: sup), .select(.left), "super+left selects previous tab")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.right, flags: sup, superKey: sup), .select(.right), "super+right selects next tab")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.left, flags: sup | Hotkeys.shift, superKey: sup), .swap(.left), "super+shift+left swaps left")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.right, flags: sup | Hotkeys.shift, superKey: sup), .swap(.right), "super+shift+right swaps right")
    for (code, num) in TabHotkeys.digitKeyCodes {
        checkEqual(TabHotkeys.action(keyCode: code, flags: sup, superKey: sup), .selectTab(num), "super+\(num) selects tab \(num)")
    }
    checkEqual(TabHotkeys.action(keyCode: 18, flags: sup | Hotkeys.shift, superKey: sup), nil, "extra shift does not match digit")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.left, flags: Hotkeys.control), .select(.left), "ctrl+left switches to previous tab")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.right, flags: Hotkeys.control), .select(.right), "ctrl+right switches to next tab")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.up, flags: Hotkeys.control), nil, "ctrl+up stays native Mission Control")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.left, flags: Hotkeys.control | Hotkeys.command), nil, "ctrl+cmd+left is not plain ctrl+arrow")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.right, flags: Hotkeys.control, superKey: sup), .select(.right), "ctrl+right works with any superKey")

    // TabBarKeys
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.left, flags: 0), .select(.left), "bar left selects previous")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.right, flags: Hotkeys.shift), .swap(.right), "bar shift+right swaps right")
    checkEqual(TabBarKeys.action(keyCode: 25, flags: 0), .selectTab(9), "bar 9 selects last tab")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.returnKey, flags: 0), .activate, "bar return activates")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.escapeKey, flags: 0), .dismiss, "bar escape dismisses")

    // TabSwipeSwitcher
    var switcher = TabSwipeSwitcher(distanceThreshold: 24, velocityThreshold: 140)
    check(switcher.feed(.began) == nil, "began emits nothing")
    check(switcher.feed(.moved(dx: -10)) == nil, "small move does not trigger")
    checkEqual(switcher.feed(.moved(dx: -20)), .right, "fingers left past threshold switches to right tab")
    check(switcher.feed(.moved(dx: -40)) == nil, "further movement in same gesture does not double-trigger")
    check(switcher.feed(.ended(velocity: -300)) == nil, "ended after trigger does not re-trigger")
    check(switcher.feed(.began) == nil, "second gesture begins cleanly")
    checkEqual(switcher.feed(.ended(velocity: 200)), .left, "quick flick right switches to left tab")
}

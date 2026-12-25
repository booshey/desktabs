import CoreGraphics
import DeskTabsCore

func runDeskTabsLayoutChecks() {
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

    let flushSplit = TabBarLayout.split(visibleFrame: visible, position: .top, hasWindows: true)
    checkEqual(flushSplit.parentFrame, visible, "default split is flush with screen visibleFrame")
    checkEqual(flushSplit.contentFrame, CGRect(x: 4, y: 67, width: 1432, height: 829), "default contentFrame has minimal 4pt side/bottom padding")
    for position in TabBarPosition.allCases {
        let hiding = TabBarLayout.split(visibleFrame: visible, position: position, barAutoHides: true, hasWindows: true)
        checkEqual(hiding.parentFrame, visible, "a hiding \(position) bar keeps the glass frame")
        checkEqual(hiding.contentFrame, visible.insetBy(dx: 4, dy: 4), "windows fill the frame with a hiding \(position) bar")
        check(hiding.barFrame == nil, "a hiding \(position) bar takes no room")
    }
    checkEqual(TabBarLayout.split(visibleFrame: visible, position: .top, barAutoHides: true, hasWindows: false).parentFrame, nil,
               "a hiding bar leaves no frame without windows")
    let pane = CGRect(x: 4, y: 40, width: 1000, height: 900)
    checkEqual(TabBarLayout.centeredFrame(ofUndersized: CGSize(width: 1000, height: 892), in: pane), nil, "a window 8pt short counts as filling its pane")
    checkEqual(TabBarLayout.centeredFrame(ofUndersized: CGSize(width: 1000, height: 880), in: pane), CGRect(x: 4, y: 50, width: 1000, height: 880), "a shorter window is centered in its pane")
    checkEqual(TabBarLayout.centeredFrame(ofUndersized: CGSize(width: 1200, height: 500), in: pane), CGRect(x: 4, y: 240, width: 1200, height: 500), "a window wider than its pane keeps to the pane's left edge")
    checkEqual(TabBarLayout.splitGap, 4, "splitGap is reduced to 4pt")

    // TabBarLayout.compute: left-aligned tabs, shrinking then scrolling on overflow
    let barFrame = topSplit.barFrame!
    let three = TabBarLayout.compute(ids: [1, 2, 3], in: barFrame, position: .top)
    check(!three.scrolls, "3 tabs fit without scrolling")
    checkEqual(three.panelFrame, barFrame, "panel spans full barFrame")
    checkEqual(three.tabFrames[0].frame.minX, TabBarLayout.horizontalInset, "first tab is left-aligned")
    checkEqual(three.tabFrames[0].frame.width, TabBarLayout.idealTabWidth, "3 tabs use idealTabWidth")

    // Drag dropIndex & reorderedFrames
    checkEqual(TabBarLayout.dropIndex(forMid: three.tabFrames[2].frame.midX + 10, isVertical: false, restingFrames: three.tabFrames, draggingID: 1),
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
    checkEqual(TabBarLayout.minTabWidth, 112, "minTabWidth keeps narrow tabs readable")
    check(many.tabFrames.allSatisfy { $0.frame.width == TabBarLayout.minTabWidth }, "overflowing tabs clamp to minTabWidth")

    // Overflow edge fade detection
    checkEqual(TabBarLayout.overflowEdges(scrollOffset: 0, contentLength: 800, viewportLength: 1000),
               TabBarOverflowEdges(leading: false, trailing: false), "non-overflowing strip has no edge fades")
    checkEqual(TabBarLayout.overflowEdges(scrollOffset: 0, contentLength: 1600, viewportLength: 1000),
               TabBarOverflowEdges(leading: false, trailing: true), "at start of overflowing strip only trailing edge fades")
    checkEqual(TabBarLayout.overflowEdges(scrollOffset: 200, contentLength: 1600, viewportLength: 1000),
               TabBarOverflowEdges(leading: true, trailing: true), "in middle of overflowing strip both edges fade")
    checkEqual(TabBarLayout.overflowEdges(scrollOffset: 600, contentLength: 1600, viewportLength: 1000),
               TabBarOverflowEdges(leading: true, trailing: false), "at end of overflowing strip only leading edge fades")

    // Rescue & fitOnScreen
    let d1 = Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: visible)
    check(TabBarLayout.needsRescue(CGRect(x: 5000, y: 100, width: 800, height: 600), displays: [d1]), "offscreen frame needs rescue")
    check(!TabBarLayout.needsRescue(CGRect(x: 100, y: 100, width: 800, height: 600), displays: [d1]), "onscreen frame does not need rescue")
    let fitted = TabBarLayout.fitOnScreen(CGRect(x: 1200, y: 800, width: 600, height: 400), in: visible)
    check(visible.contains(fitted), "fitOnScreen brings rect fully inside visibleFrame")

    // TabHotkeys: ⌃←/→, super + arrows, shift+arrows, 1-9
    let sup = Hotkeys.control | Hotkeys.option
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.left, flags: sup, superKey: sup), .swap(.left), "super+left swaps tab left")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.right, flags: sup, superKey: sup), .swap(.right), "super+right swaps tab right")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.left, flags: sup | Hotkeys.shift, superKey: sup), .swap(.left), "super+shift+left swaps left")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.right, flags: sup | Hotkeys.shift, superKey: sup), .swap(.right), "super+shift+right swaps right")
    for (code, num) in TabHotkeys.digitKeyCodes {
        checkEqual(TabHotkeys.action(keyCode: code, flags: sup, superKey: sup), .selectTab(num), "super+\(num) selects tab \(num)")
        checkEqual(TabHotkeys.action(keyCode: code, flags: Hotkeys.control, superKey: Hotkeys.command), .selectTab(num), "ctrl+\(num) selects tab \(num) with any super")
        checkEqual(TabHotkeys.action(keyCode: code, flags: Hotkeys.control | Hotkeys.shift, superKey: sup), nil, "ctrl+shift+\(num) is left to the app")
    }
    checkEqual(TabHotkeys.action(keyCode: 18, flags: sup | Hotkeys.shift, superKey: sup), nil, "extra shift does not match digit")

    // Who gets the shortcuts: a tiling app may use the same keys, so none may slip through while tabs are in use
    check(TabHotkeys.takesKeys(focusedIsTab: true, frontAppHasTab: true, barIsKey: false), "a tab's window takes shortcuts")
    check(!TabHotkeys.takesKeys(focusedIsTab: false, frontAppHasTab: true, barIsKey: false), "another window keeps its own shortcuts")
    check(TabHotkeys.takesKeys(focusedIsTab: false, frontAppHasTab: false, barIsKey: true), "an empty desktop's bar takes shortcuts")
    check(TabHotkeys.takesKeys(focusedIsTab: nil, frontAppHasTab: true, barIsKey: false), "a tab's app that hasn't reported focus yet takes shortcuts")
    check(!TabHotkeys.takesKeys(focusedIsTab: nil, frontAppHasTab: false, barIsKey: false), "an app without tabs keeps its shortcuts")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.left, flags: Hotkeys.control), .select(.left), "ctrl+left switches to previous tab")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.right, flags: Hotkeys.control), .select(.right), "ctrl+right switches to next tab")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.up, flags: Hotkeys.control), .desktop(.previous), "ctrl+up goes to the previous desktop")
    checkEqual(TabHotkeys.ctrlArrow(keyCode: Hotkeys.down, flags: Hotkeys.control), .desktop(.next), "ctrl+down goes to the next desktop")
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
    check(switcher.feed(.began(.horizontal)) == nil, "began emits nothing")
    check(switcher.feed(.moved(by: -10)) == nil, "small move does not trigger")
    checkEqual(switcher.feed(.moved(by: -20)), .tab(.right), "fingers left past threshold switches to right tab")
    check(switcher.feed(.moved(by: -40)) == nil, "further movement in same gesture does not double-trigger")
    check(switcher.feed(.ended(velocity: -300)) == nil, "ended after trigger does not re-trigger")
    check(switcher.feed(.began(.horizontal)) == nil, "second gesture begins cleanly")
    checkEqual(switcher.feed(.ended(velocity: 200)), .tab(.left), "quick flick right switches to left tab")
    _ = switcher.feed(.began(.vertical))
    checkEqual(switcher.feed(.moved(by: -30)), .desktop(.next), "fingers up goes to the next desktop")
    check(switcher.feed(.moved(by: -200)) == nil, "one desktop per swipe")
    _ = switcher.feed(.ended(velocity: -300))
    _ = switcher.feed(.began(.vertical))
    checkEqual(switcher.feed(.moved(by: 30)), .desktop(.previous), "fingers down goes to the previous desktop")
    _ = switcher.feed(.cancelled)

    // Split view in TabStrip: setSplit, adjacency, insert, swap, move, ratio, remove
    var splitStrip = TabStrip()
    for id: UInt32 in [10, 20, 30, 40] { splitStrip.insert(id, at: splitStrip.items.count) }
    splitStrip.select(id: 10)
    check(splitStrip.setSplit(left: 10, right: 30), "setSplit pairs non-adjacent tabs")
    checkEqual(splitStrip.items.map(\.id), [10, 30, 20, 40], "setSplit moves right pane immediately after left")
    checkEqual(splitStrip.activeSplit, SplitPair(leftID: 10, rightID: 30, ratio: 0.5), "activeSplit active when left pane is active")

    splitStrip.insert(50)
    checkEqual(splitStrip.items.map(\.id), [10, 30, 50, 20, 40], "insert while left split pane active places new tab after right pane")

    splitStrip.select(id: 20)
    checkEqual(splitStrip.activeSplit, nil, "activeSplit is nil when non-split tab is active")
    checkEqual(splitStrip.split, SplitPair(leftID: 10, rightID: 30, ratio: 0.5), "split pair is remembered when switching to another tab")

    splitStrip.select(id: 30)
    checkEqual(splitStrip.activeSplit, SplitPair(leftID: 10, rightID: 30, ratio: 0.5), "activeSplit returns when selecting right pane")

    check(splitStrip.swapSplitPanes(), "swapSplitPanes succeeds")
    checkEqual(splitStrip.items.map(\.id), [30, 10, 50, 20, 40], "swapSplitPanes swaps tab order")
    checkEqual(splitStrip.split, SplitPair(leftID: 30, rightID: 10, ratio: 0.5), "swapSplitPanes swaps leftID and rightID")
    checkEqual(splitStrip.activeID, 30, "swapSplitPanes preserves activeID")

    check(splitStrip.setSplitRatio(0.35), "setSplitRatio updates ratio")
    checkEqual(splitStrip.split?.ratio, 0.35, "ratio updated to 0.35")
    check(splitStrip.setSplitRatio(0.05), "setSplitRatio clamps low values")
    checkEqual(splitStrip.split?.ratio, SplitPair.minRatio, "ratio clamped to minRatio")
    check(splitStrip.nudgeSplitRatio(by: 0.05), "nudgeSplitRatio steps ratio")
    check(abs((splitStrip.split?.ratio ?? 0) - 0.25) < 0.0001, "nudgeSplitRatio incremented by 0.05")

    check(splitStrip.swap(id: 30, toward: .right), "swapping split pane with its partner swaps split sides")
    checkEqual(splitStrip.split?.leftID, 10, "leftID updated after swap")
    checkEqual(splitStrip.split?.rightID, 30, "rightID updated after swap")

    // Moving or swapping a non-split tab across a split pair keeps the split pair intact
    check(splitStrip.swap(id: 50, toward: .left), "swapping non-split tab left across split pair succeeds")
    checkEqual(splitStrip.items.map(\.id), [50, 10, 30, 20, 40], "non-split tab jumps over entire split pair")
    checkEqual(splitStrip.split?.leftID, 10, "split pair leftID stays intact after swap across")
    checkEqual(splitStrip.split?.rightID, 30, "split pair rightID stays intact after swap across")

    check(splitStrip.swap(id: 50, toward: .right), "swapping non-split tab right across split pair succeeds")
    checkEqual(splitStrip.items.map(\.id), [10, 30, 50, 20, 40], "non-split tab jumps back over entire split pair")
    checkEqual(splitStrip.split?.leftID, 10, "split pair leftID stays intact after swap right")
    checkEqual(splitStrip.split?.rightID, 30, "split pair rightID stays intact after swap right")

    check(splitStrip.move(id: 50, toIndex: 1), "moving non-split tab onto split pair boundary snaps cleanly")
    checkEqual(splitStrip.items.map(\.id), [50, 10, 30, 20, 40], "move snaps non-split tab before split pair instead of between")
    checkEqual(splitStrip.split?.leftID, 10, "split pair stays intact after move left across")
    checkEqual(splitStrip.split?.rightID, 30, "split pair rightID stays intact after move left across")

    check(splitStrip.move(id: 50, toIndex: 1), "moving non-split tab right onto split pair boundary snaps past pair")
    checkEqual(splitStrip.items.map(\.id), [10, 30, 50, 20, 40], "move snaps non-split tab after split pair instead of between")
    checkEqual(splitStrip.split?.leftID, 10, "split pair stays intact after move right across")

    // dropIndex never lands between a split pair when dragging a non-split tab
    let dragFrames = [
        TabItemFrame(id: 10, frame: CGRect(x: 0, y: 0, width: 100, height: 30)),
        TabItemFrame(id: 30, frame: CGRect(x: 105, y: 0, width: 100, height: 30)),
        TabItemFrame(id: 50, frame: CGRect(x: 210, y: 0, width: 100, height: 30)),
    ]
    let pair = SplitPair(leftID: 10, rightID: 30)
    checkEqual(TabBarLayout.dropIndex(forMid: 120, isVertical: false, restingFrames: dragFrames, draggingID: 50, split: pair),
               2, "dragging non-split tab slightly into right half of split stays after split")
    checkEqual(TabBarLayout.dropIndex(forMid: 90, isVertical: false, restingFrames: dragFrames, draggingID: 50, split: pair),
               0, "dragging non-split tab past split midpoint jumps before split")

    check(splitStrip.move(id: 30, toIndex: 4), "dragging split pane away from partner succeeds")
    checkEqual(splitStrip.split, nil, "dragging split pane apart unsplits")

    splitStrip.setSplit(left: 10, right: 50)
    check(splitStrip.remove(id: 50), "removing a split pane succeeds")
    checkEqual(splitStrip.split, nil, "removing a split pane clears split")

    // SplitPaneGeometry & splitRatio
    let content = CGRect(x: 13, y: 73, width: 1414, height: 814)
    let panes = TabBarLayout.splitPanes(in: content, ratio: 0.5, gap: 8, minPaneWidth: 240)
    checkEqual(panes.leftFrame, CGRect(x: 13, y: 73, width: 703, height: 814), "50/50 left pane width")
    checkEqual(panes.dividerFrame, CGRect(x: 716, y: 73, width: 8, height: 814), "50/50 divider sits between panes")
    checkEqual(panes.rightFrame, CGRect(x: 724, y: 73, width: 703, height: 814), "50/50 right pane width")
    checkEqual(panes.leftFrame.width + panes.dividerFrame.width + panes.rightFrame.width, content.width, "split widths sum exactly to contentFrame")

    let clampedPanes = TabBarLayout.splitPanes(in: content, ratio: 0.05, gap: 8, minPaneWidth: 240)
    check(clampedPanes.leftFrame.width >= 240, "splitPanes enforces minPaneWidth")
    let snapped = TabBarLayout.splitRatio(forDividerMidX: content.midX + 3, in: content, gap: 8, minPaneWidth: 240)
    checkEqual(snapped, 0.5, "splitRatio snaps near center to 0.5")

    // Split hotkeys
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.backslashKey, flags: sup, superKey: sup), .split(.toggle), "super+\\ toggles split")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.backslashKey, flags: sup | Hotkeys.shift, superKey: sup), .split(.swapPanes), "super+shift+\\ swaps split")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.leftBracketKey, flags: sup, superKey: sup), .split(.nudge(.left)), "super+[ resizes split left")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.rightBracketKey, flags: sup, superKey: sup), .split(.nudge(.right)), "super+] resizes split right")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.zeroKey, flags: sup, superKey: sup), .split(.resetRatio), "super+0 resets split")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.backslashKey, flags: 0), .split(.toggle), "bar \\ toggles split")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.backslashKey, flags: Hotkeys.shift), .split(.swapPanes), "bar shift+\\ swaps split")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.leftBracketKey, flags: 0), .split(.nudge(.left)), "bar [ resizes split left")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.rightBracketKey, flags: 0), .split(.nudge(.right)), "bar ] resizes split right")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.zeroKey, flags: 0), .split(.resetRatio), "bar 0 resets split")

    // New-tab `+` button layout: follows last tab when non-scrolling, pins before split button when scrolling
    let singleLayout = TabBarLayout.compute(ids: [1], in: barFrame, position: .top,
                                            trailingAccessoryLength: TabBarLayout.newTabButtonWidth)
    let singlePlus = TabBarLayout.newTabButtonFrame(in: barFrame.size, tabFrames: singleLayout.tabFrames,
                                                    scrolls: singleLayout.scrolls, trailingReservedWidth: 0)
    checkEqual(singlePlus.minX, singleLayout.tabFrames[0].frame.maxX + 6, "plus button follows single tab")
    checkEqual(singlePlus.width, 28, "plus button has 28pt diameter")
    checkEqual(singlePlus.midY, barFrame.height / 2, "plus button is vertically centered")

    let multiLayout = TabBarLayout.compute(ids: [1, 2, 3], in: barFrame, position: .top,
                                           trailingAccessoryLength: TabBarLayout.newTabButtonWidth + TabBarLayout.splitButtonWidth)
    let multiPlus = TabBarLayout.newTabButtonFrame(in: barFrame.size, tabFrames: multiLayout.tabFrames,
                                                   scrolls: multiLayout.scrolls,
                                                   trailingReservedWidth: TabBarLayout.splitButtonWidth)
    checkEqual(multiPlus.minX, multiLayout.tabFrames[2].frame.maxX + 6, "plus button follows last tab when non-scrolling")

    let overflowLayout = TabBarLayout.compute(ids: Array(1...25).map(UInt32.init), in: barFrame, position: .top,
                                              trailingAccessoryLength: TabBarLayout.newTabButtonWidth + TabBarLayout.splitButtonWidth)
    let overflowPlus = TabBarLayout.newTabButtonFrame(in: barFrame.size, tabFrames: overflowLayout.tabFrames,
                                                      scrolls: overflowLayout.scrolls,
                                                      trailingReservedWidth: TabBarLayout.splitButtonWidth)
    let splitButtonMinX = barFrame.width - TabBarLayout.horizontalInset - 28
    checkEqual(overflowPlus.maxX, splitButtonMinX - 6, "plus button pins 6pt left of split button on overflow")

    // AppPickerFilter: prefix > word-boundary > substring, case-insensitive, trims whitespace
    let sampleApps = ["Activity Monitor", "Calendar", "Safari", "System Settings", "Visual Studio Code", "Warp"]
    checkEqual(AppPickerFilter.matchingIndices(in: sampleApps, query: ""), [0, 1, 2, 3, 4, 5], "empty query returns all apps")
    checkEqual(AppPickerFilter.matchingIndices(in: sampleApps, query: "   "), [0, 1, 2, 3, 4, 5], "whitespace query returns all apps")
    checkEqual(AppPickerFilter.matchingIndices(in: sampleApps, query: "sa"), [2], "prefix match finds Safari")
    checkEqual(AppPickerFilter.matchingIndices(in: sampleApps, query: "code"), [4], "word-boundary match finds Visual Studio Code")
    let rankedApps = ["MyCode", "Visual Studio Code", "CodeRunner"]
    checkEqual(AppPickerFilter.matchingIndices(in: rankedApps, query: "code"), [2, 1, 0], "ranks prefix ahead of word-boundary ahead of substring")
    checkEqual(AppPickerFilter.matchingIndices(in: sampleApps, query: "zzz"), [], "unmatched query returns empty")

    // Quick switcher pair matching (title + app name)
    let tabPairs = [
        (primary: "Inbox — Mail", secondary: "Mail"),
        (primary: "Package.swift", secondary: "Visual Studio Code"),
        (primary: "GitHub", secondary: "Safari"),
    ]
    checkEqual(AppPickerFilter.matchingIndices(in: tabPairs, query: "safari"), [2], "pair matcher finds by app name")
    checkEqual(AppPickerFilter.matchingIndices(in: tabPairs, query: "pack"), [1], "pair matcher finds by window title")

    // RecentAppsOrder MRU deduplication & cap
    var recents: [String] = []
    for key in ["com.apple.Safari", "com.apple.Terminal", "com.apple.Notes", "com.apple.Mail", "com.apple.Music", "com.apple.Finder"] {
        recents = RecentAppsOrder.record(key, in: recents, limit: 5)
    }
    checkEqual(recents.count, 5, "recents caps at limit")
    checkEqual(recents.first, "com.apple.finder", "most recent app is first")
    recents = RecentAppsOrder.record("COM.APPLE.TERMINAL", in: recents, limit: 5)
    checkEqual(recents.first, "com.apple.terminal", "re-launching moves existing app to front case-insensitively")
    checkEqual(recents.count, 5, "re-launching does not duplicate entries")

    // Pinned tabs in TabStrip & TabBarLayout
    var pinStrip = TabStrip()
    for id: UInt32 in [10, 20, 30, 40] { pinStrip.insert(id, at: pinStrip.items.count) }
    pinStrip.select(id: 30)
    check(pinStrip.togglePin(id: 30), "pinning tab 30 succeeds")
    checkEqual(pinStrip.items.map(\.id), [30, 10, 20, 40], "pinned tab moves to leading edge")
    checkEqual(pinStrip.activeID, 30, "pinning preserves active tab")
    checkEqual(pinStrip.pinnedCount, 1, "pinnedCount tracks pinned prefix")
    check(!pinStrip.swap(id: 30, toward: .right), "cannot swap pinned tab into unpinned zone")
    check(!pinStrip.swap(id: 10, toward: .left), "cannot swap unpinned tab into pinned zone")
    check(!pinStrip.move(id: 10, toIndex: 0), "moving unpinned tab clamps after pinned tabs")
    pinStrip.insert(50, at: 0)
    checkEqual(pinStrip.items.map(\.id), [30, 50, 10, 20, 40], "inserting unpinned tab at 0 clamps after pinned tabs")
    check(pinStrip.togglePin(id: 30), "unpinning tab 30 succeeds")
    checkEqual(pinStrip.pinnedCount, 0, "unpinning clears pinnedCount")

    let pinnedLayout = TabBarLayout.compute(ids: [30, 10, 20], in: barFrame, position: .top, pinnedIDs: [30])
    checkEqual(pinnedLayout.tabFrames[0].frame.width, TabBarLayout.pinnedTabWidth, "pinned tab uses compact pinnedTabWidth")
    checkEqual(pinnedLayout.tabFrames[1].frame.width, TabBarLayout.idealTabWidth, "unpinned tabs use idealTabWidth")
    checkEqual(TabBarLayout.dropIndex(forMid: 5, isVertical: false, restingFrames: pinnedLayout.tabFrames, draggingID: 20, pinnedIDs: [30]),
               1, "dragging unpinned tab past pinned tab clamps after pinned prefix")

    // New hotkeys: super + T (app picker), super + K (quick switcher)
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.tKey, flags: sup, superKey: sup), .openAppPicker, "super+T opens app picker")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.kKey, flags: sup, superKey: sup), .openQuickSwitcher, "super+K opens quick switcher")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.tKey, flags: 0), .openAppPicker, "bar T opens app picker")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.kKey, flags: 0), .openQuickSwitcher, "bar K opens quick switcher")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.up, flags: 0), .select(.left), "bar up selects previous tab")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.down, flags: 0), .select(.right), "bar down selects next tab")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.up, flags: Hotkeys.shift), .swap(.left), "bar shift+up swaps tab up")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.down, flags: Hotkeys.shift), .swap(.right), "bar shift+down swaps tab down")

    // Vertical tab bar layout (.left and .right)
    check(TabBarPosition.left.isVertical && TabBarPosition.right.isVertical, "left and right are vertical")
    check(!TabBarPosition.top.isVertical && !TabBarPosition.bottom.isVertical, "top and bottom are horizontal")

    let leftSplit = TabBarLayout.split(visibleFrame: visible, position: .left, sidebarWidth: 200,
                                       outerMargin: 6, contentPadding: 7, hasWindows: true)
    checkEqual(leftSplit.parentFrame, expectedParent, "left split uses same parent frame")
    checkEqual(leftSplit.barFrame, CGRect(x: 6, y: 31, width: 200, height: 863), "left bar sits inside left edge of parent")
    checkEqual(leftSplit.contentFrame, CGRect(x: 206, y: 38, width: 1221, height: 849), "content sits right of left sidebar")

    let rightSplit = TabBarLayout.split(visibleFrame: visible, position: .right, sidebarWidth: 200,
                                        outerMargin: 6, contentPadding: 7, hasWindows: true)
    checkEqual(rightSplit.parentFrame, expectedParent, "right split uses same parent frame")
    checkEqual(rightSplit.contentFrame, CGRect(x: 13, y: 38, width: 1221, height: 849), "content sits left of right sidebar")
    checkEqual(rightSplit.barFrame, CGRect(x: 1234, y: 31, width: 200, height: 863), "right bar sits inside right edge of parent")

    let vBarFrame = leftSplit.barFrame!
    let vThree = TabBarLayout.compute(ids: [1, 2, 3], in: vBarFrame, position: .left,
                                      trailingAccessoryLength: TabBarLayout.verticalFooterHeight)
    check(!vThree.scrolls, "3 vertical tabs fit without scrolling")
    checkEqual(vThree.tabFrames[0].frame.minX, TabBarLayout.horizontalInset, "vertical tab inset from left")
    checkEqual(vThree.tabFrames[0].frame.width, vBarFrame.width - 2 * TabBarLayout.horizontalInset, "vertical tab spans sidebar width")
    checkEqual(vThree.tabFrames[0].frame.height, TabBarLayout.verticalTabHeight, "vertical tab uses verticalTabHeight")
    checkEqual(vThree.tabFrames[1].frame.minY, vThree.tabFrames[0].frame.maxY + TabBarLayout.tabSpacing, "vertical tabs stack top-to-bottom")

    let vPlus = TabBarLayout.newTabButtonFrame(in: vBarFrame.size, tabFrames: vThree.tabFrames,
                                               scrolls: vThree.scrolls, position: .left,
                                               trailingReservedWidth: TabBarLayout.splitButtonWidth)
    checkEqual(vPlus.midX, vBarFrame.width / 2, "vertical plus button is horizontally centered in sidebar")
    checkEqual(vPlus.minY, vThree.tabFrames[2].frame.maxY + 6, "vertical plus button follows last tab when not scrolling")

    let vSplitBtn = TabBarLayout.splitButtonFrame(in: vBarFrame.size, tabFrames: vThree.tabFrames,
                                                  scrolls: vThree.scrolls, position: .left)
    checkEqual(vSplitBtn.midX, vBarFrame.width / 2, "vertical split button is horizontally centered at bottom when not overflowing")
    checkEqual(vSplitBtn.maxY, vBarFrame.height - TabBarLayout.bottomInset, "vertical split button sits at bottom inset")

    let vMany = TabBarLayout.compute(ids: Array(1...40).map(UInt32.init), in: vBarFrame, position: .left,
                                     trailingAccessoryLength: TabBarLayout.verticalFooterHeight)
    check(vMany.scrolls, "40 vertical tabs enable vertical scrolling")
    check(vMany.contentHeight > vBarFrame.height, "overflowing vertical contentHeight exceeds sidebar height")
    let vManyPlus = TabBarLayout.newTabButtonFrame(in: vBarFrame.size, tabFrames: vMany.tabFrames,
                                                   scrolls: vMany.scrolls, position: .left,
                                                   trailingReservedWidth: TabBarLayout.splitButtonWidth)
    let vManySplitBtn = TabBarLayout.splitButtonFrame(in: vBarFrame.size, tabFrames: vMany.tabFrames,
                                                      scrolls: vMany.scrolls, position: .left)
    checkEqual(vManyPlus.maxY, vBarFrame.height - TabBarLayout.bottomInset, "vertical plus button pins to bottom on overflow")
    checkEqual(vManySplitBtn.maxY, vManyPlus.maxY, "vertical split button shares bottom row with plus on overflow")
    check(vManyPlus.maxX < vManySplitBtn.minX, "overflow footer plus and split buttons sit side-by-side without overlap")
    checkEqual((vManyPlus.minX + vManySplitBtn.maxX) / 2, vBarFrame.width / 2, "overflow footer button pair is centered in sidebar")

    // Vertical drag dropIndex & reorderedFrames
    checkEqual(TabBarLayout.dropIndex(forMid: vThree.tabFrames[2].frame.midY + 10, isVertical: true,
                                      restingFrames: vThree.tabFrames, draggingID: 1),
               2, "dragging first vertical tab past last midpoint targets index 2")
    let vReordered = TabBarLayout.reorderedFrames(from: vThree.tabFrames, draggingID: 1, targetIndex: 2, isVertical: true)
    checkEqual(vReordered.map(\.id), [2, 3, 1], "vertical reorderedFrames shifts remaining tabs up")
    checkEqual(vReordered[0].frame.minY, vThree.tabFrames[0].frame.minY, "vertical reorderedFrames preserves top inset")

    // Preview card placement for left and right sidebars
    let leftCard = TabBarLayout.previewCardFrame(anchorRect: CGRect(x: 14, y: 120, width: 184, height: 34),
                                                 cardSize: CGSize(width: 300, height: 220),
                                                 barPosition: .left, barFrame: vBarFrame, visibleFrame: visible)
    checkEqual(leftCard.minX, vBarFrame.maxX + 10, "left sidebar places preview card to the right of bar")
    let rightBarFrame = rightSplit.barFrame!
    let rightCard = TabBarLayout.previewCardFrame(anchorRect: CGRect(x: 1242, y: 120, width: 184, height: 34),
                                                  cardSize: CGSize(width: 300, height: 220),
                                                  barPosition: .right, barFrame: rightBarFrame, visibleFrame: visible)
    checkEqual(rightCard.maxX, rightBarFrame.minX - 10, "right sidebar places preview card to the left of bar")
}

/// A split pair and the pinned section constrain each other; these cover where they meet.
func runPinnedSplitChecks() {
    func strip(pinned: [UInt32]) -> TabStrip {
        var s = TabStrip()
        for id: UInt32 in [1, 2, 3, 4] { s.insert(id, at: s.items.count) }
        for id in pinned { s.togglePin(id: id) }
        return s
    }

    var s = strip(pinned: [1, 2])
    s.setSplit(left: 1, right: 3)
    checkEqual(s.items.map(\.id), [2, 1, 3, 4], "splitting a pinned tab with an unpinned one keeps pinned tabs first")
    checkEqual(s.pinnedCount, 2, "both pins still count after a mixed split")
    s.move(id: 4, toIndex: 0)
    checkEqual(s.items.map(\.id), [2, 1, 3, 4], "an unpinned tab can't be dragged ahead of pins or into the pair")
    check(!s.swap(id: 4, toward: .left), "an unpinned tab can't jump a pair that straddles the pinned boundary")
    checkEqual(s.split, SplitPair(leftID: 1, rightID: 3), "the mixed split survives other tabs moving")

    s = strip(pinned: [])
    s.setSplit(left: 1, right: 2)
    s.togglePin(id: 2)
    checkEqual(s.split, SplitPair(leftID: 1, rightID: 2), "pinning the right pane leaves both windows on their sides")
    checkEqual(s.items.map(\.id), [2, 1, 3, 4], "the pinned half of the pair joins the pinned section")
    s.swapSplitPanes()
    checkEqual(s.split, SplitPair(leftID: 2, rightID: 1), "swapping a mixed pair swaps panes")
    checkEqual(s.items.map(\.id), [2, 1, 3, 4], "swapping a mixed pair keeps pinned tabs first")

    s = strip(pinned: [])
    s.setSplit(left: 3, right: 4)
    s.togglePin(id: 4)
    checkEqual(s.items.map(\.id), [4, 3, 1, 2], "pinning one half brings its partner along")
    checkEqual(s.split, SplitPair(leftID: 3, rightID: 4), "pinning one half keeps the split")
    s.insert(9, at: 1)
    checkEqual(s.items.map(\.id), [4, 3, 9, 1, 2], "a returning window can't land inside the pair")
    s.togglePin(id: 4)
    checkEqual(s.items.map(\.id), [3, 4, 9, 1, 2], "unpinning restores left-pane-first tab order")

    let frames = TabBarLayout.compute(ids: [2, 1, 3, 4], in: CGRect(x: 0, y: 0, width: 1400, height: 42), position: .top,
                                      pinnedIDs: [1, 2]).tabFrames
    checkEqual(TabBarLayout.dropIndex(forMid: 0, isVertical: false, restingFrames: frames, draggingID: 4,
                                      split: SplitPair(leftID: 1, rightID: 3), pinnedIDs: [1, 2]),
               3, "drag preview keeps an unpinned tab after a straddling pair")
    checkEqual(TabBarLayout.dropIndex(forMid: 2000, isVertical: false, restingFrames: frames, draggingID: 2,
                                      split: SplitPair(leftID: 1, rightID: 3), pinnedIDs: [1, 2]),
               0, "drag preview keeps a pinned tab before a straddling pair")
}

func runSplitFitChecks() {
    let content = CGRect(x: 0, y: 0, width: 1004, height: 800)   // 1000 usable after the 4 pt gap
    checkEqual(TabBarLayout.splitRatio(fittingLeftWidth: 300, rightWidth: 700, in: content, ratio: 0.3), nil, "windows that fit keep the ratio")
    checkEqual(TabBarLayout.splitRatio(fittingLeftWidth: 450, rightWidth: 700, in: content, ratio: 0.3), 0.45, "a left window that won't shrink gets its width")
    checkEqual(TabBarLayout.splitRatio(fittingLeftWidth: 700, rightWidth: 400, in: content, ratio: 0.7), 0.6, "a right window that won't shrink gets its width")
    checkEqual(TabBarLayout.splitRatio(fittingLeftWidth: 600, rightWidth: 600, in: content, ratio: 0.5), nil, "no ratio helps when neither fits")

    let visible = CGRect(x: 0, y: 33, width: 1440, height: 867)
    for position in TabBarPosition.allCases {
        let geometry = TabBarLayout.split(visibleFrame: visible, position: position, hasWindows: true)
        let pane = TabBarLayout.splitPanes(in: geometry.contentFrame, ratio: 0.5).rightFrame
        let card = TabBarLayout.paneCardFrame(pane: pane, cardSize: CGSize(width: 304, height: 420), visibleFrame: visible)
        check(pane.contains(card), "split app picker sits inside the empty pane with the bar on \(position.rawValue)")
    }
}

func runCommandShortcutChecks() {
    let ctrlOpt = Hotkeys.control | Hotkeys.option
    for superKey in [Hotkeys.command, Hotkeys.shift, Hotkeys.option, Hotkeys.control] {
        for key in [Hotkeys.tKey, Hotkeys.kKey, Hotkeys.zeroKey, Hotkeys.leftBracketKey, Hotkeys.rightBracketKey, Hotkeys.backslashKey] {
            checkEqual(TabHotkeys.action(keyCode: key, flags: superKey, superKey: superKey), nil, "a single-key super leaves key \(key) to the app")
        }
        checkEqual(TabHotkeys.action(keyCode: Hotkeys.tKey, flags: ctrlOpt, superKey: superKey), .openAppPicker, "ctrl+opt+T works with any super")
        for arrow in [Hotkeys.up, Hotkeys.down] where superKey != Hotkeys.control {   // ⌃↑/↓ always switch desktops
            checkEqual(TabHotkeys.action(keyCode: arrow, flags: superKey, superKey: superKey), nil, "a single-key super leaves up and down to the app")
        }
    }
    for superKey in [ctrlOpt, Hotkeys.command, Hotkeys.shift] {
        checkEqual(TabHotkeys.action(keyCode: Hotkeys.up, flags: ctrlOpt, superKey: superKey), .moveToDesktop(.previous), "ctrl+opt+up takes the tab to the previous desktop")
        checkEqual(TabHotkeys.action(keyCode: Hotkeys.down, flags: ctrlOpt, superKey: superKey), .moveToDesktop(.next), "ctrl+opt+down takes the tab to the next desktop")
    }
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.up, flags: Hotkeys.control, superKey: ctrlOpt), .desktop(.previous), "ctrl+up changes desktop whatever super is")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.up, flags: ctrlOpt | Hotkeys.shift, superKey: ctrlOpt), nil, "ctrl+opt+shift+up is left alone")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.up, flags: Hotkeys.control), .desktop(.previous), "previous desktop works when the bar has focus")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.down, flags: Hotkeys.control), .desktop(.next), "next desktop works when the bar has focus")
    checkEqual(TabBarKeys.action(keyCode: Hotkeys.down, flags: 0), .select(.right), "plain down still moves along the tabs")
}

func runDesktopSwitcherLayoutChecks() {
    let bar = CGSize(width: 1000, height: 42), side = CGSize(width: 200, height: 800)
    let s = TabBarLayout.switcherFrame(in: bar, position: .top, idealWidth: 90)
    checkEqual(s, CGRect(x: 8, y: 7, width: 90, height: 28), "sits at the start of a horizontal bar")
    checkEqual(TabBarLayout.leadingAccessoryLength(switcherFrame: s, position: .top), 98, "tabs start after it")
    checkEqual(TabBarLayout.switcherFrame(in: bar, position: .top, idealWidth: 400).width, 160, "long names truncate")
    checkEqual(TabBarLayout.switcherFrame(in: bar, position: .top, idealWidth: 20).width, 72, "short names keep a clickable width")
    let v = TabBarLayout.switcherFrame(in: side, position: .left, idealWidth: 90)
    checkEqual(v, CGRect(x: 8, y: 6, width: 184, height: 28), "fills the top of a sidebar")
    checkEqual(TabBarLayout.leadingAccessoryLength(switcherFrame: v, position: .left), 34, "sidebar tabs start below it")
}

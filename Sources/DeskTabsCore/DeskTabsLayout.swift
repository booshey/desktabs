import CoreGraphics

/// Left or right direction along the tab strip.
public enum TabSide: Equatable, Sendable {
    case left, right
}

/// Which side of a side-by-side split view a window occupies.
public enum SplitPane: Equatable, Sendable {
    case left, right

    public var opposite: SplitPane { self == .left ? .right : .left }
}

/// A side-by-side split of two windows inside a DeskTabs group.
public struct SplitPair: Equatable, Sendable {
    public static let minRatio: CGFloat = 0.2
    public static let maxRatio: CGFloat = 0.8
    public static let defaultRatio: CGFloat = 0.5
    public static let resizeStep: CGFloat = 0.05

    public var leftID: UInt32
    public var rightID: UInt32
    /// Fraction of usable split width (excluding divider gap) allocated to the left pane.
    public var ratio: CGFloat

    public init(leftID: UInt32, rightID: UInt32, ratio: CGFloat = defaultRatio) {
        self.leftID = leftID
        self.rightID = rightID
        self.ratio = Self.clampRatio(ratio)
    }

    public static func clampRatio(_ value: CGFloat) -> CGFloat {
        min(max(value, minRatio), maxRatio)
    }

    public func contains(_ id: UInt32) -> Bool { leftID == id || rightID == id }

    public func pane(for id: UInt32) -> SplitPane? {
        if leftID == id { return .left }
        if rightID == id { return .right }
        return nil
    }

    public func partner(of id: UInt32) -> UInt32? {
        if leftID == id { return rightID }
        if rightID == id { return leftID }
        return nil
    }

    public mutating func swap() {
        Swift.swap(&leftID, &rightID)
    }
}

/// Everything a shortcut, button, menu, divider, or picker can ask a display's split view to do.
public enum SplitCommand: Equatable, Sendable {
    case toggle
    case unsplit
    case swapPanes
    case resetRatio
    /// Keyboard resize by one step.
    case nudge(TabSide)
    /// Divider drag. `finished` is true on mouse-up.
    case drag(ratio: CGFloat, finished: Bool)
    /// Puts `windowID` on the left and offers a picker for the right pane.
    case pickPartner(windowID: UInt32)
    case completePick(windowID: UInt32)
    case cancelPick
    /// Pairs `windowID` with the active tab, placing `windowID` on `side`.
    case pair(windowID: UInt32, side: SplitPane)
}

/// Computed frames for a side-by-side split inside `contentFrame`.
public struct SplitPaneGeometry: Equatable, Sendable {
    public let leftFrame: CGRect
    public let rightFrame: CGRect
    public let dividerFrame: CGRect
    public let effectiveRatio: CGFloat

    public init(leftFrame: CGRect, rightFrame: CGRect, dividerFrame: CGRect, effectiveRatio: CGFloat) {
        self.leftFrame = leftFrame
        self.rightFrame = rightFrame
        self.dividerFrame = dividerFrame
        self.effectiveRatio = effectiveRatio
    }
}

/// A window's neighbouring tabs when it temporarily leaves the desktop (e.g. minimized).
public struct TabNeighbours: Equatable, Sendable {
    public let left: UInt32?
    public let right: UInt32?
    public init(left: UInt32?, right: UInt32?) {
        self.left = left
        self.right = right
    }
}

/// Where the DeskTabs floating tab bar sits inside the Liquid Glass parent window.
public enum TabBarPosition: String, CaseIterable, Equatable, Sendable {
    case top, bottom, left, right

    public var isVertical: Bool { self == .left || self == .right }
}

/// One window tab in a DeskTabs desktop group.
public struct TabItem: Equatable, Sendable {
    public let id: UInt32
    public init(id: UInt32) { self.id = id }
}

/// Placed frame for one tab inside the bar's content coordinate space (x right, y top-down).
public struct TabItemFrame: Equatable, Sendable {
    public let id: UInt32
    public let frame: CGRect

    public init(id: UInt32, frame: CGRect) {
        self.id = id
        self.frame = frame
    }
}

/// Ordered tabs for one desktop on one display in DeskTabs.
public struct TabStrip: Equatable, Sendable {
    public private(set) var items: [TabItem] = []
    public private(set) var activeIndex: Int?
    public private(set) var split: SplitPair?
    public private(set) var pinnedIDs: Set<UInt32> = []
    public init() {}

    public var activeID: UInt32? { activeIndex.map { items[$0].id } }
    public func isPinned(_ id: UInt32) -> Bool { pinnedIDs.contains(id) }
    public var pinnedCount: Int { items.prefix(while: { pinnedIDs.contains($0.id) }).count }

    /// The split pair when one of its two panes is currently active.
    public var activeSplit: SplitPair? {
        guard let split, let activeID, split.contains(activeID) else { return nil }
        return split
    }

    public func index(of id: UInt32) -> Int? { items.firstIndex { $0.id == id } }

    public func neighbours(of id: UInt32) -> TabNeighbours? {
        guard let i = index(of: id) else { return nil }
        return TabNeighbours(left: i > 0 ? items[i - 1].id : nil,
                             right: i + 1 < items.count ? items[i + 1].id : nil)
    }

    public func returnIndex(_ neighbours: TabNeighbours) -> Int? {
        if let left = neighbours.left, let i = index(of: left) { return i + 1 }
        if let right = neighbours.right, let i = index(of: right) { return i }
        return nil
    }

    /// Inserts right after the active tab (or after the active split pair) when `index` is nil.
    public mutating func insert(_ id: UInt32, at index: Int? = nil) {
        guard self.index(of: id) == nil else { return }
        let defaultAt: Int
        if let s = activeSplit, let ri = self.index(of: s.rightID) {
            defaultAt = ri + 1
        } else {
            defaultAt = activeIndex.map { $0 + 1 } ?? items.count
        }
        let minAt = pinnedCount
        let at = min(max(index ?? defaultAt, minAt), items.count)
        items.insert(TabItem(id: id), at: at)
        if let a = activeIndex {
            if at <= a { activeIndex = a + 1 }
        } else {
            activeIndex = at
        }
        reuniteSplit()
    }

    @discardableResult
    public mutating func remove(id: UInt32) -> Bool {
        guard let i = index(of: id) else { return false }
        if split?.contains(id) == true { split = nil }
        pinnedIDs.remove(id)
        items.remove(at: i)
        if items.isEmpty {
            activeIndex = nil
        } else if let a = activeIndex {
            if i < a { activeIndex = a - 1 }
            else if i == a { activeIndex = min(a, items.count - 1) }
        }
        return true
    }

    /// Pins a tab to the left edge of the strip, or unpins it back into the unpinned section.
    @discardableResult
    public mutating func togglePin(id: UInt32) -> Bool {
        guard let from = index(of: id) else { return false }
        let active = activeID
        let item = items.remove(at: from)
        let dest = pinnedCount
        if pinnedIDs.remove(id) == nil { pinnedIDs.insert(id) }
        items.insert(item, at: dest)
        activeIndex = active.flatMap(index(of:))
        reuniteSplit()
        return true
    }

    @discardableResult
    public mutating func select(id: UInt32) -> Bool {
        guard let i = index(of: id) else { return false }
        activeIndex = i
        return true
    }

    /// Steps active tab one slot left or right. Returns the new active window ID, or nil at an end.
    @discardableResult
    public mutating func step(toward side: TabSide) -> UInt32? {
        guard !items.isEmpty else { return nil }
        let current = activeIndex ?? 0
        let next = side == .left ? current - 1 : current + 1
        guard items.indices.contains(next) else { return nil }
        activeIndex = next
        return items[next].id
    }

    /// Browser-standard 1–9 selection: 1–8 select exact 1-based tab; 9 selects the last tab (like Safari/Chrome ⌘9).
    @discardableResult
    public mutating func selectNumber(_ number: Int) -> UInt32? {
        guard !items.isEmpty, (1...9).contains(number) else { return nil }
        let target = number == 9 ? items.count - 1 : number - 1
        guard items.indices.contains(target) else { return nil }
        activeIndex = target
        return items[target].id
    }

    @discardableResult
    public mutating func swap(id: UInt32, toward side: TabSide) -> Bool {
        guard let i = index(of: id) else { return false }
        let j = side == .left ? i - 1 : i + 1
        guard items.indices.contains(j) else { return false }
        let otherID = items[j].id
        guard isPinned(id) == isPinned(otherID) else { return false }
        if let s = split, !s.contains(id), s.contains(otherID),
           let li = index(of: s.leftID), let ri = index(of: s.rightID) {
            // A pair straddling the pinned boundary can't be jumped without leaving this tab's section.
            guard isPinned(s.leftID) == isPinned(s.rightID) else { return false }
            // Jump the non-split tab across the entire split pair so the pair stays intact.
            let active = activeID
            let item = items.remove(at: i)
            let dest = side == .left ? min(li, ri) : max(li, ri)
            items.insert(item, at: min(max(dest, 0), items.count))
            activeIndex = active.flatMap(index(of:))
            return true
        }
        items.swapAt(i, j)
        if activeIndex == i { activeIndex = j } else if activeIndex == j { activeIndex = i }
        if var s = split {
            if s.contains(id) && s.contains(otherID) {
                s.swap()
                split = s
            } else {
                dissolveSplitIfSeparated()
            }
        }
        return true
    }

    @discardableResult
    public mutating func move(id: UInt32, toIndex destination: Int) -> Bool {
        guard let from = index(of: id), !items.isEmpty else { return false }
        let zoneMin = isPinned(id) ? 0 : pinnedCount
        let zoneMax = isPinned(id) ? max(0, pinnedCount - 1) : items.count - 1
        var to = min(max(destination, zoneMin), zoneMax)
        guard from != to else { return false }
        let active = activeID
        let item = items.remove(at: from)
        if let s = split, !s.contains(id),
           let li = index(of: s.leftID), let ri = index(of: s.rightID),
           li + 1 == ri, to == ri {
            // Avoid splitting the pair in half: snap to the side the dragged tab is heading toward.
            to = from > to ? li : ri + 1
        }
        let clampedTo = min(max(to, zoneMin), min(zoneMax, items.count))
        items.insert(item, at: clampedTo)
        activeIndex = active.flatMap(index(of:))
        if split?.contains(id) == true {
            dissolveSplitIfSeparated()
        } else {
            reuniteSplit()
        }
        return index(of: id) != from
    }

    /// Pairs two distinct tabs in this strip into a side-by-side split view and moves them next to each other.
    @discardableResult
    public mutating func setSplit(left: UInt32, right: UInt32, ratio: CGFloat = SplitPair.defaultRatio) -> Bool {
        guard left != right, index(of: left) != nil, index(of: right) != nil else { return false }
        split = SplitPair(leftID: left, rightID: right, ratio: ratio)
        reuniteSplit()
        return true
    }

    @discardableResult
    public mutating func unsplit() -> Bool {
        guard split != nil else { return false }
        split = nil
        return true
    }

    @discardableResult
    public mutating func swapSplitPanes() -> Bool {
        guard var s = split, let li = index(of: s.leftID), let ri = index(of: s.rightID) else { return false }
        let active = activeID
        if isPinned(s.leftID) == isPinned(s.rightID) { items.swapAt(li, ri) }
        activeIndex = active.flatMap(index(of:))
        s.swap()
        split = s
        return true
    }

    @discardableResult
    public mutating func setSplitRatio(_ ratio: CGFloat) -> Bool {
        guard var s = split else { return false }
        let clamped = SplitPair.clampRatio(ratio)
        guard abs(clamped - s.ratio) > 0.0001 else { return false }
        s.ratio = clamped
        split = s
        return true
    }

    @discardableResult
    public mutating func nudgeSplitRatio(by delta: CGFloat) -> Bool {
        guard let s = split else { return false }
        return setSplitRatio(s.ratio + delta)
    }

    /// Moves the split pair back together after an edit to some other tab or to a pin.
    /// Tabs in the same pin section sit left pane first. When only one is pinned, the pair straddles the
    /// pinned boundary, so tab order can differ from pane order and neither window has to change sides.
    private mutating func reuniteSplit() {
        guard let s = split else { return }
        guard let leftIndex = index(of: s.leftID), index(of: s.rightID) != nil else {
            split = nil
            return
        }
        let active = activeID
        let straddles = isPinned(s.leftID) != isPinned(s.rightID)
        let firstID = straddles && isPinned(s.rightID) ? s.rightID : s.leftID
        let secondID = firstID == s.leftID ? s.rightID : s.leftID
        let beforeLeft = items[..<leftIndex].filter { !s.contains($0.id) }.count
        items.removeAll { s.contains($0.id) }
        items.insert(contentsOf: [TabItem(id: firstID), TabItem(id: secondID)], at: straddles ? pinnedCount : beforeLeft)
        activeIndex = active.flatMap(index(of:))
    }

    /// Ends the split when the user moved one of its own tabs away from the other.
    private mutating func dissolveSplitIfSeparated() {
        guard var s = split, let li = index(of: s.leftID), let ri = index(of: s.rightID), abs(li - ri) == 1 else {
            split = nil
            return
        }
        if ri < li, isPinned(s.leftID) == isPinned(s.rightID) {
            s.swap()
            split = s
        }
    }

    /// Adds another strip's tabs after this one's. Pins survive; the other split survives only if this strip has none.
    public mutating func absorb(_ other: TabStrip) {
        let active = activeID ?? other.activeID
        for item in other.items {
            insert(item.id, at: items.count)
            if other.isPinned(item.id), !isPinned(item.id) { togglePin(id: item.id) }
        }
        if split == nil, let s = other.split { setSplit(left: s.leftID, right: s.rightID, ratio: s.ratio) }
        if let active { select(id: active) }
    }

    /// Initial adoption order: left to right by window minX, ties by window ID.
    public static func adopt(_ windows: [(id: UInt32, frame: CGRect)]) -> [UInt32] {
        windows
            .sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.id < $1.id }
            .map(\.id)
    }
}

/// Vertical split of a display's visible frame into the Liquid Glass parent frame, the floating tab bar band,
/// and the padded full-width window content area inside the parent frame.
public struct TabBarGeometry: Equatable, Sendable {
    public let parentFrame: CGRect?
    public let barFrame: CGRect?
    public let contentFrame: CGRect

    public init(parentFrame: CGRect?, barFrame: CGRect?, contentFrame: CGRect) {
        self.parentFrame = parentFrame
        self.barFrame = barFrame
        self.contentFrame = contentFrame
    }
}

/// Computed layout for the floating DeskTabs tab bar.
public struct TabBarComputedLayout: Equatable, Sendable {
    /// Full-width or full-height bar frame in global AX coordinates.
    public let panelFrame: CGRect
    /// Total horizontal scrollable width inside the bar.
    public let contentWidth: CGFloat
    /// Total vertical scrollable height inside the bar.
    public let contentHeight: CGFloat
    /// True when tabs overflow and scroll along the bar's primary axis.
    public let scrolls: Bool
    /// Each tab's frame in bar content coordinates (top-left origin).
    public let tabFrames: [TabItemFrame]

    public init(panelFrame: CGRect, contentWidth: CGFloat, contentHeight: CGFloat? = nil, scrolls: Bool, tabFrames: [TabItemFrame]) {
        self.panelFrame = panelFrame
        self.contentWidth = contentWidth
        self.contentHeight = contentHeight ?? panelFrame.height
        self.scrolls = scrolls
        self.tabFrames = tabFrames
    }
}

/// Which edges of a horizontally scrolling tab strip currently have clipped tabs offscreen.
public struct TabBarOverflowEdges: Equatable, Sendable {
    public let leading: Bool
    public let trailing: Bool

    public init(leading: Bool, trailing: Bool) {
        self.leading = leading
        self.trailing = trailing
    }
}

/// Pure geometry for the Liquid Glass parent window, floating pill tab bar, hover preview cards, and window rescue.
public enum TabBarLayout {
    public static let outerMargin: CGFloat = 0
    public static let contentPadding: CGFloat = 4
    public static let defaultBarHeight: CGFloat = 42
    public static let defaultSidebarWidth: CGFloat = 200
    public static let verticalTabHeight: CGFloat = 34
    public static let verticalFooterHeight: CGFloat = 40
    public static let minimumContentHeight: CGFloat = 120
    public static let horizontalInset: CGFloat = 8
    public static let topInset: CGFloat = 6
    public static let bottomInset: CGFloat = 6
    public static let tabSpacing: CGFloat = 5
    public static let idealTabWidth: CGFloat = 192
    public static let minTabWidth: CGFloat = 112
    public static let pinnedTabWidth: CGFloat = 44
    public static let frameTolerance: CGFloat = 2
    public static let splitGap: CGFloat = 4
    public static let parkedTitleBarHeight: CGFloat = 32
    public static let parkedTitleBarAllowance: CGFloat = 96
    public static let minSplitPaneWidth: CGFloat = 240
    public static let splitButtonWidth: CGFloat = 34
    public static let newTabButtonWidth: CGFloat = 38
    public static let minSwitcherWidth: CGFloat = 72
    public static let maxSwitcherWidth: CGFloat = 160
    public static let switcherHeight: CGFloat = 28

    /// Splits `visibleFrame` into a padded Liquid Glass parent frame, a seamless floating tab strip inside it,
    /// and the inner `contentFrame` where wrapped windows sit with minimal glass padding on all sides.
    /// A bar that hides itself takes no room, so there is no `barFrame` and windows fill the parent frame.
    public static func split(visibleFrame: CGRect, position: TabBarPosition,
                             barHeight: CGFloat = defaultBarHeight,
                             sidebarWidth: CGFloat = defaultSidebarWidth,
                             outerMargin: CGFloat = outerMargin,
                             contentPadding: CGFloat = contentPadding,
                             barAutoHides: Bool = false,
                             hasWindows: Bool) -> TabBarGeometry {
        let parent = visibleFrame.insetBy(dx: outerMargin, dy: outerMargin)
        if barAutoHides {
            let content = parent.insetBy(dx: contentPadding, dy: contentPadding)
            guard hasWindows, content.height >= minimumContentHeight, content.width >= 200 else {
                return TabBarGeometry(parentFrame: nil, barFrame: nil, contentFrame: visibleFrame)
            }
            return TabBarGeometry(parentFrame: parent, barFrame: nil, contentFrame: content)
        }
        switch position {
        case .top, .bottom:
            let innerHeight = parent.height - barHeight - contentPadding
            let innerWidth = parent.width - 2 * contentPadding
            guard hasWindows, innerHeight >= minimumContentHeight, innerWidth >= 200 else {
                return TabBarGeometry(parentFrame: nil, barFrame: nil, contentFrame: visibleFrame)
            }
            if position == .top {
                let bar = CGRect(x: parent.minX, y: parent.minY, width: parent.width, height: barHeight)
                let content = CGRect(x: parent.minX + contentPadding, y: parent.minY + barHeight,
                                     width: innerWidth, height: innerHeight)
                return TabBarGeometry(parentFrame: parent, barFrame: bar, contentFrame: content)
            } else {
                let content = CGRect(x: parent.minX + contentPadding, y: parent.minY + contentPadding,
                                     width: innerWidth, height: innerHeight)
                let bar = CGRect(x: parent.minX, y: parent.maxY - barHeight, width: parent.width, height: barHeight)
                return TabBarGeometry(parentFrame: parent, barFrame: bar, contentFrame: content)
            }
        case .left, .right:
            let innerWidth = parent.width - sidebarWidth - contentPadding
            let innerHeight = parent.height - 2 * contentPadding
            guard hasWindows, innerHeight >= minimumContentHeight, innerWidth >= 200 else {
                return TabBarGeometry(parentFrame: nil, barFrame: nil, contentFrame: visibleFrame)
            }
            if position == .left {
                let bar = CGRect(x: parent.minX, y: parent.minY, width: sidebarWidth, height: parent.height)
                let content = CGRect(x: parent.minX + sidebarWidth, y: parent.minY + contentPadding,
                                     width: innerWidth, height: innerHeight)
                return TabBarGeometry(parentFrame: parent, barFrame: bar, contentFrame: content)
            } else {
                let content = CGRect(x: parent.minX + contentPadding, y: parent.minY + contentPadding,
                                     width: innerWidth, height: innerHeight)
                let bar = CGRect(x: parent.maxX - sidebarWidth, y: parent.minY, width: sidebarWidth, height: parent.height)
                return TabBarGeometry(parentFrame: parent, barFrame: bar, contentFrame: content)
            }
        }
    }

    /// Computes floating pill tab frames inside `barFrame`, reserving `trailingAccessoryLength` along the primary axis
    /// (width on the right for horizontal bars, height at the bottom for vertical sidebars).
    /// In horizontal mode, pinned tabs take a compact fixed `pinnedTabWidth`; in vertical mode, all tabs stack full-width.
    public static func compute(ids: [UInt32], in barFrame: CGRect,
                               position: TabBarPosition,
                               trailingAccessoryLength: CGFloat = 0,
                               pinnedIDs: Set<UInt32> = []) -> TabBarComputedLayout {
        if position.isVertical {
            let scrollViewportHeight = max(verticalTabHeight, barFrame.height - trailingAccessoryLength)
            guard !ids.isEmpty else {
                return TabBarComputedLayout(panelFrame: barFrame, contentWidth: barFrame.width,
                                            contentHeight: scrollViewportHeight, scrolls: false, tabFrames: [])
            }
            let tabWidth = max(44, barFrame.width - 2 * horizontalInset)
            let tabHeight = verticalTabHeight
            let spacingTotal = tabSpacing * CGFloat(max(ids.count - 1, 0))
            let totalTabsHeight = tabHeight * CGFloat(ids.count) + spacingTotal
            let availableHeight = max(verticalTabHeight, scrollViewportHeight - topInset - bottomInset)
            let contentHeight = max(scrollViewportHeight, totalTabsHeight + topInset + bottomInset)
            let scrolls = totalTabsHeight > availableHeight + 0.5

            var y = topInset
            let frames = ids.map { id -> TabItemFrame in
                defer { y += tabHeight + tabSpacing }
                return TabItemFrame(id: id, frame: CGRect(x: horizontalInset, y: y, width: tabWidth, height: tabHeight))
            }
            return TabBarComputedLayout(panelFrame: barFrame, contentWidth: barFrame.width,
                                        contentHeight: contentHeight, scrolls: scrolls, tabFrames: frames)
        }

        let scrollViewportWidth = max(minTabWidth, barFrame.width - trailingAccessoryLength)
        guard !ids.isEmpty else {
            return TabBarComputedLayout(panelFrame: barFrame, contentWidth: scrollViewportWidth,
                                        contentHeight: barFrame.height, scrolls: false, tabFrames: [])
        }
        let availableWidth = max(minTabWidth, scrollViewportWidth - 2 * horizontalInset)
        let spacingTotal = tabSpacing * CGFloat(max(ids.count - 1, 0))
        let pinnedCount = ids.reduce(0) { $0 + (pinnedIDs.contains($1) ? 1 : 0) }
        let unpinnedCount = ids.count - pinnedCount
        let pinnedTotalWidth = pinnedTabWidth * CGFloat(pinnedCount)
        let unpinnedWidth: CGFloat
        if unpinnedCount > 0 {
            let maxPerUnpinned = ((availableWidth - spacingTotal - pinnedTotalWidth) / CGFloat(unpinnedCount)).rounded(.down)
            unpinnedWidth = min(idealTabWidth, max(minTabWidth, maxPerUnpinned))
        } else {
            unpinnedWidth = idealTabWidth
        }
        let totalTabsWidth = pinnedTotalWidth + unpinnedWidth * CGFloat(unpinnedCount) + spacingTotal
        let contentWidth = max(scrollViewportWidth, totalTabsWidth + 2 * horizontalInset)
        let scrolls = totalTabsWidth > availableWidth + 0.5

        let tabHeight = max(20, barFrame.height - topInset - bottomInset)
        let tabY: CGFloat = topInset

        var x = horizontalInset
        let frames = ids.map { id -> TabItemFrame in
            let w = pinnedIDs.contains(id) ? pinnedTabWidth : unpinnedWidth
            defer { x += w + tabSpacing }
            return TabItemFrame(id: id, frame: CGRect(x: x, y: tabY, width: w, height: tabHeight))
        }
        return TabBarComputedLayout(panelFrame: barFrame, contentWidth: contentWidth,
                                    contentHeight: barFrame.height, scrolls: scrolls, tabFrames: frames)
    }

    /// Places the desktop switcher at the start of a horizontal bar, or across the top of a vertical sidebar.
    public static func switcherFrame(in barSize: CGSize, position: TabBarPosition, idealWidth: CGFloat) -> CGRect {
        if position.isVertical {
            return CGRect(x: horizontalInset, y: topInset, width: max(0, barSize.width - 2 * horizontalInset), height: switcherHeight)
        }
        return CGRect(x: horizontalInset, y: ((barSize.height - switcherHeight) / 2).rounded(),
                      width: min(max(idealWidth, minSwitcherWidth), maxSwitcherWidth), height: switcherHeight)
    }

    /// How much of the bar's main axis the switcher takes before the tabs.
    public static func leadingAccessoryLength(switcherFrame: CGRect, position: TabBarPosition) -> CGFloat {
        position.isVertical ? switcherFrame.maxY : switcherFrame.maxX
    }

    /// Places the new-tab `+` button immediately after the last tab, or pinned to the trailing edge of the tab
    /// viewport when tabs overflow and scroll.
    public static func newTabButtonFrame(in barSize: CGSize, tabFrames: [TabItemFrame], scrolls: Bool,
                                         position: TabBarPosition = .top,
                                         trailingReservedWidth: CGFloat = 0,
                                         buttonSize: CGFloat = 28, spacing: CGFloat = 6) -> CGRect {
        if position.isVertical {
            let pinnedY = max(topInset, barSize.height - bottomInset - buttonSize)
            let rawY: CGFloat
            if scrolls {
                rawY = pinnedY
            } else if let lastMaxY = tabFrames.last?.frame.maxY {
                rawY = min(lastMaxY + spacing, pinnedY)
            } else {
                rawY = topInset
            }
            let hasSplitButton = trailingReservedWidth > 0
            let sharesFooterRow = hasSplitButton && (scrolls || rawY + buttonSize + spacing > pinnedY)
            if sharesFooterRow {
                let pairGap: CGFloat = 8
                let pairWidth = buttonSize * 2 + pairGap
                let leftX = ((barSize.width - pairWidth) / 2).rounded()
                return CGRect(x: leftX, y: pinnedY.rounded(), width: buttonSize, height: buttonSize)
            }
            let x = ((barSize.width - buttonSize) / 2).rounded()
            return CGRect(x: x, y: rawY.rounded(), width: buttonSize, height: buttonSize)
        }
        let pinnedX = max(horizontalInset, barSize.width - horizontalInset - trailingReservedWidth - buttonSize)
        let x: CGFloat
        if scrolls {
            x = pinnedX
        } else if let lastMaxX = tabFrames.last?.frame.maxX {
            x = min(lastMaxX + spacing, pinnedX)
        } else {
            x = horizontalInset
        }
        let y = ((barSize.height - buttonSize) / 2).rounded()
        return CGRect(x: x.rounded(), y: y, width: buttonSize, height: buttonSize)
    }

    /// Places the Split View button at the trailing end of a horizontal bar, or centered at the bottom of a vertical
    /// sidebar (pairing side-by-side with the `+` button when `+` reaches the bottom footer).
    public static func splitButtonFrame(in barSize: CGSize, tabFrames: [TabItemFrame], scrolls: Bool,
                                        position: TabBarPosition = .top,
                                        buttonSize: CGFloat = 28, spacing: CGFloat = 6) -> CGRect {
        if position.isVertical {
            let pinnedY = max(topInset, barSize.height - bottomInset - buttonSize)
            let plusRawY = scrolls ? pinnedY : (tabFrames.last.map { min($0.frame.maxY + spacing, pinnedY) } ?? topInset)
            let sharesFooterRow = scrolls || plusRawY + buttonSize + spacing > pinnedY
            if sharesFooterRow {
                let pairGap: CGFloat = 8
                let pairWidth = buttonSize * 2 + pairGap
                let leftX = ((barSize.width - pairWidth) / 2).rounded()
                return CGRect(x: leftX + buttonSize + pairGap, y: pinnedY.rounded(), width: buttonSize, height: buttonSize)
            }
            let x = ((barSize.width - buttonSize) / 2).rounded()
            return CGRect(x: x, y: pinnedY.rounded(), width: buttonSize, height: buttonSize)
        }
        let x = barSize.width - horizontalInset - buttonSize
        let y = ((barSize.height - buttonSize) / 2).rounded()
        return CGRect(x: x.rounded(), y: y, width: buttonSize, height: buttonSize)
    }

    /// Reports whether horizontally scrollable tabs extend past the leading and/or trailing viewport edges.
    public static func overflowEdges(scrollOffset: CGFloat, contentLength: CGFloat,
                                     viewportLength: CGFloat, tolerance: CGFloat = 1) -> TabBarOverflowEdges {
        let maxOffset = max(0, contentLength - viewportLength)
        guard maxOffset > tolerance else {
            return TabBarOverflowEdges(leading: false, trailing: false)
        }
        return TabBarOverflowEdges(
            leading: scrollOffset > tolerance,
            trailing: scrollOffset < maxOffset - tolerance
        )
    }

    /// Splits `contentFrame` horizontally into left pane, divider gap, and right pane using `ratio`.
    public static func splitPanes(in contentFrame: CGRect, ratio: CGFloat,
                                  gap: CGFloat = splitGap,
                                  minPaneWidth: CGFloat = minSplitPaneWidth) -> SplitPaneGeometry {
        let usableWidth = max(0, contentFrame.width - gap)
        let minR: CGFloat
        let maxR: CGFloat
        if usableWidth > 0 {
            let widthMinRatio = min(0.5, minPaneWidth / usableWidth)
            minR = max(SplitPair.minRatio, widthMinRatio)
            maxR = min(SplitPair.maxRatio, 1 - widthMinRatio)
        } else {
            minR = 0.5
            maxR = 0.5
        }
        let clamped = minR <= maxR ? min(max(ratio, minR), maxR) : 0.5
        let leftWidth = (usableWidth * clamped).rounded()
        let rightWidth = max(0, usableWidth - leftWidth)
        let leftFrame = CGRect(x: contentFrame.minX, y: contentFrame.minY, width: leftWidth, height: contentFrame.height)
        let dividerFrame = CGRect(x: leftFrame.maxX, y: contentFrame.minY, width: gap, height: contentFrame.height)
        let rightFrame = CGRect(x: dividerFrame.maxX, y: contentFrame.minY, width: rightWidth, height: contentFrame.height)
        let effectiveRatio = usableWidth > 0 ? leftWidth / usableWidth : 0.5
        return SplitPaneGeometry(leftFrame: leftFrame, rightFrame: rightFrame, dividerFrame: dividerFrame, effectiveRatio: effectiveRatio)
    }

    /// Converts a divider center X coordinate (in AX coordinates) into a clamped split ratio, with optional center snap.
    public static func splitRatio(forDividerMidX midX: CGFloat, in contentFrame: CGRect,
                                  gap: CGFloat = splitGap,
                                  minPaneWidth: CGFloat = minSplitPaneWidth,
                                  snapCenterThreshold: CGFloat = 0.015) -> CGFloat {
        let usableWidth = contentFrame.width - gap
        guard usableWidth > 0 else { return SplitPair.defaultRatio }
        let raw = (midX - contentFrame.minX - gap / 2) / usableWidth
        let snapped = abs(raw - 0.5) <= snapCenterThreshold ? 0.5 : raw
        let widthMinRatio = min(0.5, minPaneWidth / usableWidth)
        let minR = max(SplitPair.minRatio, widthMinRatio)
        let maxR = min(SplitPair.maxRatio, 1 - widthMinRatio)
        return minR <= maxR ? min(max(snapped, minR), maxR) : 0.5
    }

    /// Ratio that gives a window wider than its pane enough room to stop covering its partner.
    /// Nil when both windows already fit, or when neither does and no ratio can help.
    public static func splitRatio(fittingLeftWidth leftWidth: CGFloat, rightWidth: CGFloat,
                                  in contentFrame: CGRect, ratio: CGFloat, gap: CGFloat = splitGap,
                                  tolerance: CGFloat = 8) -> CGFloat? {
        let usableWidth = contentFrame.width - gap
        guard usableWidth > 0 else { return nil }
        let panes = splitPanes(in: contentFrame, ratio: ratio, gap: gap)
        let leftOverflows = leftWidth > panes.leftFrame.width + tolerance
        let rightOverflows = rightWidth > panes.rightFrame.width + tolerance
        guard leftOverflows != rightOverflows else { return nil }
        let wanted = leftOverflows ? leftWidth / usableWidth : 1 - rightWidth / usableWidth
        let fitted = splitPanes(in: contentFrame, ratio: wanted, gap: gap).effectiveRatio
        return abs(fitted - panes.effectiveRatio) > 0.0001 ? fitted : nil
    }

    /// Centers the split-launch app picker over the empty `pane`, near its top, clamped inside `visibleFrame`.
    public static func paneCardFrame(pane: CGRect, cardSize: CGSize, visibleFrame: CGRect,
                                     margin: CGFloat = 12) -> CGRect {
        let maxX = max(visibleFrame.minX + margin, visibleFrame.maxX - margin - cardSize.width)
        let maxY = max(visibleFrame.minY + margin, visibleFrame.maxY - margin - cardSize.height)
        let x = min(max(pane.midX - cardSize.width / 2, visibleFrame.minX + margin), maxX)
        let y = min(max(pane.minY + pane.height * 0.16, visibleFrame.minY + margin), maxY)
        return CGRect(x: x.rounded(), y: y.rounded(), width: cardSize.width, height: cardSize.height)
    }

    /// Destination index in `restingFrames` when dragging `draggingID` along the primary axis (`midX` or `midY`).
    /// When `split` is provided and `draggingID` is not part of it, never returns an index between the two split panes.
    /// When `pinnedIDs` is non-empty, keeps pinned tabs in the pinned prefix and unpinned tabs in the unpinned suffix.
    public static func dropIndex(forMid mid: CGFloat, isVertical: Bool, restingFrames: [TabItemFrame],
                                 draggingID: UInt32, split: SplitPair? = nil,
                                 pinnedIDs: Set<UInt32> = []) -> Int? {
        guard restingFrames.contains(where: { $0.id == draggingID }) else { return nil }
        let others = restingFrames.filter { $0.id != draggingID }
        var raw = others.prefix { mid > (isVertical ? $0.frame.midY : $0.frame.midX) }.count
        if !pinnedIDs.isEmpty {
            let otherPinnedCount = others.prefix(while: { pinnedIDs.contains($0.id) }).count
            if pinnedIDs.contains(draggingID) {
                raw = min(raw, otherPinnedCount)
            } else {
                raw = max(raw, otherPinnedCount)
            }
        }
        if let split, !split.contains(draggingID),
           let li = others.firstIndex(where: { $0.id == split.leftID }),
           let ri = others.firstIndex(where: { $0.id == split.rightID }) {
            let lo = min(li, ri), hi = max(li, ri)
            if lo + 1 == hi, raw == hi {
                // A pair straddling the pinned boundary leaves only one side inside the dragged tab's section.
                if pinnedIDs.contains(split.leftID) != pinnedIDs.contains(split.rightID) {
                    return pinnedIDs.contains(draggingID) ? lo : hi + 1
                }
                let groupMid = isVertical
                    ? (others[lo].frame.minY + others[hi].frame.maxY) / 2
                    : (others[lo].frame.minX + others[hi].frame.maxX) / 2
                return mid <= groupMid ? lo : hi + 1
            }
        }
        return raw
    }

    /// Recomputes each tab's frame when `draggingID` is previewed at `targetIndex` in `restingFrames`.
    public static func reorderedFrames(from restingFrames: [TabItemFrame], draggingID: UInt32,
                                       targetIndex: Int, isVertical: Bool = false) -> [TabItemFrame] {
        guard let from = restingFrames.firstIndex(where: { $0.id == draggingID }),
              let first = restingFrames.first else { return restingFrames }
        let clampedTarget = min(max(targetIndex, 0), restingFrames.count - 1)
        var ordered = restingFrames
        let dragged = ordered.remove(at: from)
        ordered.insert(dragged, at: clampedTarget)

        if isVertical {
            var y = first.frame.minY
            return ordered.map { item in
                defer { y += item.frame.height + tabSpacing }
                let frame = CGRect(x: item.frame.minX, y: y, width: item.frame.width, height: item.frame.height)
                return TabItemFrame(id: item.id, frame: frame)
            }
        }
        var x = first.frame.minX
        return ordered.map { item in
            defer { x += item.frame.width + tabSpacing }
            let frame = CGRect(x: x, y: item.frame.minY, width: item.frame.width, height: item.frame.height)
            return TabItemFrame(id: item.id, frame: frame)
        }
    }

    /// Places a hover preview card anchored to `anchorRect` (AX coordinates of the hovered tab),
    /// directly adjacent to the tab bar (below `.top`, above `.bottom`, right of `.left`, left of `.right`),
    /// clamped inside `visibleFrame`.
    public static func previewCardFrame(anchorRect: CGRect, cardSize: CGSize, barPosition: TabBarPosition,
                                        barFrame: CGRect, visibleFrame: CGRect,
                                        spacing: CGFloat = 10, margin: CGFloat = 12) -> CGRect {
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - cardSize.width)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - cardSize.height)

        let idealX: CGFloat
        let idealY: CGFloat
        switch barPosition {
        case .top:
            idealX = (anchorRect.midX - cardSize.width / 2).rounded()
            idealY = barFrame.maxY + spacing
        case .bottom:
            idealX = (anchorRect.midX - cardSize.width / 2).rounded()
            idealY = barFrame.minY - spacing - cardSize.height
        case .left:
            idealX = barFrame.maxX + spacing
            idealY = (anchorRect.midY - cardSize.height / 2).rounded()
        case .right:
            idealX = barFrame.minX - spacing - cardSize.width
            idealY = (anchorRect.midY - cardSize.height / 2).rounded()
        }
        let x = min(max(idealX.rounded(), minX), maxX)
        let y = min(max(idealY.rounded(), minY), maxY)
        return CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height)
    }

    /// Fits `windowSize` inside `maxSize` while preserving its aspect ratio.
    public static func previewImageSize(windowSize: CGSize, maxSize: CGSize) -> CGSize {
        guard windowSize.width > 0, windowSize.height > 0, maxSize.width > 0, maxSize.height > 0 else {
            return CGSize(width: min(maxSize.width, 280), height: min(maxSize.height, 180))
        }
        let scale = min(maxSize.width / windowSize.width, maxSize.height / windowSize.height)
        let w = max(100, (windowSize.width * scale).rounded())
        let h = max(72, (windowSize.height * scale).rounded())
        return CGSize(width: min(w, maxSize.width), height: min(h, maxSize.height))
    }

    /// Where a window goes that is clearly smaller than its pane, or nil when it fills it.
    public static func centeredFrame(ofUndersized size: CGSize, in pane: CGRect) -> CGRect? {
        guard size.width < pane.width - 8 || size.height < pane.height - 8 else { return nil }
        return CGRect(x: (pane.minX + max(0, pane.width - size.width) / 2).rounded(),
                      y: (pane.minY + max(0, pane.height - size.height) / 2).rounded(),
                      width: size.width, height: size.height)
    }

    /// True when two rects match within `frameTolerance` on origin and size.
    public static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= frameTolerance && abs(a.minY - b.minY) <= frameTolerance
            && abs(a.width - b.width) <= frameTolerance && abs(a.height - b.height) <= frameTolerance
    }

    /// Less than 5% of the window's area is on any display.
    public static func needsRescue(_ frame: CGRect, displays: [Display]) -> Bool {
        let onScreen = displays.reduce(CGFloat(0)) { sum, d in
            let i = d.frame.intersection(frame)
            return sum + (i.isNull ? 0 : i.width * i.height)
        }
        return onScreen < frame.width * frame.height * 0.05
    }

    /// Where a window on another desktop waits: a bottom corner of its display with 1 pt of its width left on screen,
    /// so macOS keeps it on that display. macOS also lifts it to keep the title bar visible. Uses the corner where that
    /// covers the least of any other display, right on a tie.
    public static func parkedOrigin(for size: CGSize, on display: Display, among displays: [Display]) -> CGPoint {
        let y = display.frame.maxY - 1
        let right = CGPoint(x: display.frame.maxX - 1, y: y)
        let left = CGPoint(x: display.frame.minX - size.width + 1, y: y)
        func covered(_ origin: CGPoint) -> CGFloat {
            displays.reduce(0) { sum, d in
                guard d.id != display.id else { return sum }
                let lifted = CGPoint(x: origin.x, y: display.frame.maxY - parkedTitleBarHeight)
                let i = d.frame.intersection(CGRect(origin: lifted, size: size))
                return sum + (i.isNull ? 0 : i.width * i.height)
            }
        }
        return covered(left) < covered(right) ? left : right
    }

    /// Whether a window is where `parkedOrigin` put it. macOS keeps its title bar on screen, so it can sit higher.
    public static func isParked(_ frame: CGRect, at origin: CGPoint) -> Bool {
        abs(frame.minX - origin.x) <= frameTolerance && abs(frame.minY - origin.y) <= parkedTitleBarAllowance
    }

    /// Moves (and if needed shrinks) `frame` to lie inside `visible`.
    public static func fitOnScreen(_ frame: CGRect, in visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Global keyboard shortcuts while DeskTabs is active.
public enum TabAction: Equatable, Sendable {
    case select(TabSide)
    case swap(TabSide)
    case selectTab(Int)   // 1...9 (9 = last tab)
    case split(SplitCommand)
    case openAppPicker
    case openQuickSwitcher
    case desktop(DesktopStep)
    /// Takes the focused window's tab along to the desktop.
    case moveToDesktop(DesktopStep)
}

/// Keyboard shortcuts when DeskTabs is active: ⌃ + arrow goes somewhere, ⌃⌥ + arrow takes the tab along.
/// ⌃ + ←/→ (native desktop-switch keys) switch tabs, ⌃ + ↑/↓ (Mission Control and App Exposé) switch desktops, super + ←/→ (or super + ⇧ + ←/→) reorder tab / move across displays,
/// ⌃ or super + 1–9 jump to tab (9 = last tab).
/// Split, picker, switcher, and move-to-desktop shortcuts always use ⌃⌥, whatever `super` is: a single-key super such as ⌘ or ⇧
/// would take ⌘T, ⌘[ or a typed capital T away from the focused app.
public enum TabHotkeys {
    /// macOS virtual key codes for ANSI top-row digits 1...9.
    public static let digitKeyCodes: [(keyCode: Int64, number: Int)] = [
        (18, 1), (19, 2), (20, 3), (21, 4), (23, 5), (22, 6), (26, 7), (28, 8), (25, 9),
    ]

    /// While DeskTabs is active, native macOS ⌃← / ⌃→ (normally switch desktops) switch window tabs, and ⌃↑ / ⌃↓
    /// (normally Mission Control and App Exposé) switch DeskTabs desktops.
    public static func ctrlArrow(keyCode: Int64, flags: UInt64) -> TabAction? {
        guard flags & Hotkeys.relevant == Hotkeys.control else { return nil }
        switch keyCode {
        case Hotkeys.left: return .select(.left)
        case Hotkeys.right: return .select(.right)
        case Hotkeys.up: return .desktop(.previous)
        case Hotkeys.down: return .desktop(.next)
        default: return nil
        }
    }

    public static let commandModifiers: UInt64 = Hotkeys.control | Hotkeys.option

    private static func command(keyCode: Int64, flags: UInt64) -> TabAction? {
        switch (flags & Hotkeys.relevant, keyCode) {
        case (commandModifiers, Hotkeys.backslashKey): return .split(.toggle)
        case (commandModifiers | Hotkeys.shift, Hotkeys.backslashKey): return .split(.swapPanes)
        case (commandModifiers, Hotkeys.leftBracketKey): return .split(.nudge(.left))
        case (commandModifiers, Hotkeys.rightBracketKey): return .split(.nudge(.right))
        case (commandModifiers, Hotkeys.zeroKey): return .split(.resetRatio)
        case (commandModifiers, Hotkeys.tKey): return .openAppPicker
        case (commandModifiers, Hotkeys.kKey): return .openQuickSwitcher
        case (commandModifiers, Hotkeys.up): return .moveToDesktop(.previous)
        case (commandModifiers, Hotkeys.down): return .moveToDesktop(.next)
        default: return nil
        }
    }

    /// Whether DeskTabs takes its shortcuts now, or leaves them to other apps. `focusedIsTab` is nil when no window has
    /// focus or its app hasn't said which one does, as right after a desktop switch.
    public static func takesKeys(focusedIsTab: Bool?, frontAppHasTab: Bool, barIsKey: Bool) -> Bool {
        barIsKey || (focusedIsTab ?? frontAppHasTab)
    }

    public static func action(keyCode: Int64, flags: UInt64, superKey: UInt64) -> TabAction? {
        if let ctrl = ctrlArrow(keyCode: keyCode, flags: flags) { return ctrl }
        if let command = command(keyCode: keyCode, flags: flags) { return command }
        let held = flags & Hotkeys.relevant
        if held == Hotkeys.control, let digit = digitKeyCodes.first(where: { $0.keyCode == keyCode })?.number {
            return .selectTab(digit)
        }
        guard superKey != 0 else { return nil }
        guard held & superKey == superKey else { return nil }
        let extra = held & ~superKey

        if extra == 0 {
            if let digit = digitKeyCodes.first(where: { $0.keyCode == keyCode })?.number {
                return .selectTab(digit)
            }
            switch keyCode {
            case Hotkeys.left: return .swap(.left)
            case Hotkeys.right: return .swap(.right)
            default: return nil
            }
        }
        if extra == Hotkeys.shift, superKey & Hotkeys.shift == 0 {
            switch keyCode {
            case Hotkeys.left: return .swap(.left)
            case Hotkeys.right: return .swap(.right)
            default: return nil
            }
        }
        return nil
    }
}

/// Keyboard actions when the DeskTabs tab bar itself is the active (key) window.
public enum TabBarKeyAction: Equatable, Sendable {
    case select(TabSide)
    case swap(TabSide)
    case selectTab(Int)
    case split(SplitCommand)
    case openAppPicker
    case openQuickSwitcher
    case desktop(DesktopStep)
    case activate
    case dismiss
}

public enum TabBarKeys {
    public static func action(keyCode: Int64, flags: UInt64) -> TabBarKeyAction? {
        let held = flags & Hotkeys.relevant
        if held == 0, let digit = TabHotkeys.digitKeyCodes.first(where: { $0.keyCode == keyCode })?.number {
            return .selectTab(digit)
        }
        if held == Hotkeys.control {
            if keyCode == Hotkeys.up { return .desktop(.previous) }
            if keyCode == Hotkeys.down { return .desktop(.next) }
        }
        switch keyCode {
        case Hotkeys.left, Hotkeys.up:
            return held == 0 ? .select(.left) : held == Hotkeys.shift ? .swap(.left) : nil
        case Hotkeys.right, Hotkeys.down:
            return held == 0 ? .select(.right) : held == Hotkeys.shift ? .swap(.right) : nil
        case Hotkeys.backslashKey:
            return held == 0 ? .split(.toggle) : held == Hotkeys.shift ? .split(.swapPanes) : nil
        case Hotkeys.leftBracketKey:
            return held == 0 ? .split(.nudge(.left)) : nil
        case Hotkeys.rightBracketKey:
            return held == 0 ? .split(.nudge(.right)) : nil
        case Hotkeys.zeroKey:
            return held == 0 ? .split(.resetRatio) : nil
        case Hotkeys.tKey:
            return held == 0 ? .openAppPicker : nil
        case Hotkeys.kKey:
            return held == 0 ? .openQuickSwitcher : nil
        case Hotkeys.returnKey, Hotkeys.enterKey, Hotkeys.spaceKey:
            return held == 0 ? .activate : nil
        case Hotkeys.escapeKey:
            return held == 0 ? .dismiss : nil
        default:
            return nil
        }
    }
}

/// What one swipe does.
public enum SwipeStep: Equatable, Sendable {
    case tab(TabSide)
    case desktop(DesktopStep)
}

/// Converts a multi-finger swipe (`SwipeEvent`) into a single step per gesture, as if the fingers pushed the content:
/// right shows the tab to the left, left the tab to the right, up the next desktop, and down the previous one.
public struct TabSwipeSwitcher: Sendable {
    public var distanceThreshold: CGFloat
    public var velocityThreshold: CGFloat

    private var active = false
    private var triggered = false
    private var axis = SwipeAxis.horizontal
    private var distance: CGFloat = 0

    public init(distanceThreshold: CGFloat = 24, velocityThreshold: CGFloat = 140) {
        self.distanceThreshold = distanceThreshold
        self.velocityThreshold = velocityThreshold
    }

    public mutating func feed(_ event: SwipeEvent) -> SwipeStep? {
        switch event {
        case .began(let axis):
            active = true
            triggered = false
            self.axis = axis
            distance = 0
            return nil
        case .moved(let delta):
            guard active, !triggered else { return nil }
            distance += delta
            if abs(distance) >= distanceThreshold {
                triggered = true
                return step(forward: distance < 0)
            }
            return nil
        case .ended(let velocity):
            defer { reset() }
            guard active, !triggered else { return nil }
            if abs(velocity) >= velocityThreshold {
                return step(forward: velocity < 0)
            }
            if abs(distance) >= distanceThreshold * 0.5 {
                return step(forward: distance < 0)
            }
            return nil
        case .cancelled, .touchedDown, .lifted:
            if case .cancelled = event { reset() }
            return nil
        }
    }

    public mutating func reset() {
        active = false
        triggered = false
        distance = 0
    }

    private func step(forward: Bool) -> SwipeStep {
        switch axis {
        case .horizontal: return .tab(forward ? .right : .left)
        case .vertical: return .desktop(forward ? .next : .previous)
        }
    }
}

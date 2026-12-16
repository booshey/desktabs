import CoreGraphics

/// Left or right direction along the tab strip.
public enum TabSide: Equatable, Sendable {
    case left, right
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

/// Where the Desktab floating tab bar sits inside the Liquid Glass parent window.
public enum TabBarPosition: String, CaseIterable, Equatable, Sendable {
    case top, bottom
}

/// One window tab in a Desktab desktop group.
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

/// Ordered tabs for one desktop on one display in Desktab.
public struct TabStrip: Equatable, Sendable {
    public private(set) var items: [TabItem] = []
    public private(set) var activeIndex: Int?
    public init() {}

    public var activeID: UInt32? { activeIndex.map { items[$0].id } }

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

    /// Inserts right after the active tab when `index` is nil (or at the end when empty).
    public mutating func insert(_ id: UInt32, at index: Int? = nil) {
        guard self.index(of: id) == nil else { return }
        let at = min(max(index ?? (activeIndex.map { $0 + 1 } ?? items.count), 0), items.count)
        items.insert(TabItem(id: id), at: at)
        if let a = activeIndex {
            if at <= a { activeIndex = a + 1 }
        } else {
            activeIndex = at
        }
    }

    @discardableResult
    public mutating func remove(id: UInt32) -> Bool {
        guard let i = index(of: id) else { return false }
        items.remove(at: i)
        if items.isEmpty {
            activeIndex = nil
        } else if let a = activeIndex {
            if i < a { activeIndex = a - 1 }
            else if i == a { activeIndex = min(a, items.count - 1) }
        }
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
        items.swapAt(i, j)
        if activeIndex == i { activeIndex = j } else if activeIndex == j { activeIndex = i }
        return true
    }

    @discardableResult
    public mutating func move(id: UInt32, toIndex destination: Int) -> Bool {
        guard let from = index(of: id), !items.isEmpty else { return false }
        let to = min(max(destination, 0), items.count - 1)
        guard from != to else { return false }
        let active = activeID
        let item = items.remove(at: from)
        items.insert(item, at: to)
        activeIndex = active.flatMap(index(of:))
        return true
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

/// Computed layout for the floating Desktab tab bar.
public struct TabBarComputedLayout: Equatable, Sendable {
    /// Full-width bar frame in global AX coordinates.
    public let panelFrame: CGRect
    /// Total horizontal scrollable width inside the bar.
    public let contentWidth: CGFloat
    /// True when tabs overflow even at minimum width and scroll horizontally.
    public let scrolls: Bool
    /// Each tab's frame in bar content coordinates (top-left origin).
    public let tabFrames: [TabItemFrame]

    public init(panelFrame: CGRect, contentWidth: CGFloat, scrolls: Bool, tabFrames: [TabItemFrame]) {
        self.panelFrame = panelFrame
        self.contentWidth = contentWidth
        self.scrolls = scrolls
        self.tabFrames = tabFrames
    }
}

/// Pure geometry for the Liquid Glass parent window, floating pill tab bar, hover preview cards, and window rescue.
public enum TabBarLayout {
    public static let outerMargin: CGFloat = 6
    public static let contentPadding: CGFloat = 7
    public static let defaultBarHeight: CGFloat = 42
    public static let minimumContentHeight: CGFloat = 120
    public static let horizontalInset: CGFloat = 8
    public static let topInset: CGFloat = 6
    public static let bottomInset: CGFloat = 6
    public static let tabSpacing: CGFloat = 5
    public static let idealTabWidth: CGFloat = 192
    public static let minTabWidth: CGFloat = 88
    public static let frameTolerance: CGFloat = 2

    /// Splits `visibleFrame` into a padded Liquid Glass parent frame, a seamless floating tab strip inside it,
    /// and the inner `contentFrame` where wrapped windows sit with minimal glass padding on all sides.
    public static func split(visibleFrame: CGRect, position: TabBarPosition,
                             barHeight: CGFloat = defaultBarHeight,
                             outerMargin: CGFloat = outerMargin,
                             contentPadding: CGFloat = contentPadding,
                             hasWindows: Bool) -> TabBarGeometry {
        let parent = visibleFrame.insetBy(dx: outerMargin, dy: outerMargin)
        let innerHeight = parent.height - barHeight - contentPadding
        let innerWidth = parent.width - 2 * contentPadding
        guard hasWindows, innerHeight >= minimumContentHeight, innerWidth >= 200 else {
            return TabBarGeometry(parentFrame: nil, barFrame: nil, contentFrame: visibleFrame)
        }
        switch position {
        case .top:
            let bar = CGRect(x: parent.minX, y: parent.minY, width: parent.width, height: barHeight)
            let content = CGRect(x: parent.minX + contentPadding, y: parent.minY + barHeight,
                                 width: innerWidth, height: innerHeight)
            return TabBarGeometry(parentFrame: parent, barFrame: bar, contentFrame: content)
        case .bottom:
            let content = CGRect(x: parent.minX + contentPadding, y: parent.minY + contentPadding,
                                 width: innerWidth, height: innerHeight)
            let bar = CGRect(x: parent.minX, y: parent.maxY - barHeight, width: parent.width, height: barHeight)
            return TabBarGeometry(parentFrame: parent, barFrame: bar, contentFrame: content)
        }
    }

    /// Computes left-aligned floating pill tab frames inside `barFrame`.
    public static func compute(ids: [UInt32], in barFrame: CGRect,
                               position: TabBarPosition) -> TabBarComputedLayout {
        guard !ids.isEmpty else {
            return TabBarComputedLayout(panelFrame: barFrame, contentWidth: barFrame.width, scrolls: false, tabFrames: [])
        }
        let availableWidth = max(minTabWidth, barFrame.width - 2 * horizontalInset)
        let spacingTotal = tabSpacing * CGFloat(max(ids.count - 1, 0))
        let maxPerTab = ((availableWidth - spacingTotal) / CGFloat(ids.count)).rounded(.down)
        let tabWidth = min(idealTabWidth, max(minTabWidth, maxPerTab))
        let totalTabsWidth = tabWidth * CGFloat(ids.count) + spacingTotal
        let contentWidth = max(barFrame.width, totalTabsWidth + 2 * horizontalInset)
        let scrolls = totalTabsWidth > availableWidth + 0.5

        let tabHeight = max(20, barFrame.height - topInset - bottomInset)
        let tabY: CGFloat = topInset

        var x = horizontalInset
        let frames = ids.map { id -> TabItemFrame in
            defer { x += tabWidth + tabSpacing }
            return TabItemFrame(id: id, frame: CGRect(x: x, y: tabY, width: tabWidth, height: tabHeight))
        }
        return TabBarComputedLayout(panelFrame: barFrame, contentWidth: contentWidth, scrolls: scrolls, tabFrames: frames)
    }

    /// Destination index in `restingFrames` when dragging `draggingID` so its horizontal center is `midX`.
    public static func dropIndex(forMidX midX: CGFloat, restingFrames: [TabItemFrame], draggingID: UInt32) -> Int? {
        guard restingFrames.contains(where: { $0.id == draggingID }) else { return nil }
        let others = restingFrames.filter { $0.id != draggingID }
        return others.prefix { midX > $0.frame.midX }.count
    }

    /// Recomputes each tab's frame when `draggingID` is previewed at `targetIndex` in `restingFrames`.
    public static func reorderedFrames(from restingFrames: [TabItemFrame], draggingID: UInt32,
                                       targetIndex: Int) -> [TabItemFrame] {
        guard let from = restingFrames.firstIndex(where: { $0.id == draggingID }),
              let first = restingFrames.first else { return restingFrames }
        let clampedTarget = min(max(targetIndex, 0), restingFrames.count - 1)
        var ordered = restingFrames
        let dragged = ordered.remove(at: from)
        ordered.insert(dragged, at: clampedTarget)

        var x = first.frame.minX
        return ordered.map { item in
            defer { x += item.frame.width + tabSpacing }
            let frame = CGRect(x: x, y: item.frame.minY, width: item.frame.width, height: item.frame.height)
            return TabItemFrame(id: item.id, frame: frame)
        }
    }

    /// Places a hover preview card anchored to `anchorRect` (AX coordinates of the hovered tab),
    /// directly below a `.top` bar or directly above a `.bottom` bar, clamped inside `visibleFrame`.
    public static func previewCardFrame(anchorRect: CGRect, cardSize: CGSize, barPosition: TabBarPosition,
                                        barFrame: CGRect, visibleFrame: CGRect,
                                        spacing: CGFloat = 10, margin: CGFloat = 12) -> CGRect {
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - margin - cardSize.width)
        let idealX = (anchorRect.midX - cardSize.width / 2).rounded()
        let x = min(max(idealX, minX), maxX)

        let idealY: CGFloat = switch barPosition {
        case .bottom: barFrame.minY - spacing - cardSize.height
        case .top: barFrame.maxY + spacing
        }
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - margin - cardSize.height)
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

    /// Moves (and if needed shrinks) `frame` to lie inside `visible`.
    public static func fitOnScreen(_ frame: CGRect, in visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Global keyboard shortcuts while Desktab is active.
public enum TabAction: Equatable, Sendable {
    case select(TabSide)
    case swap(TabSide)
    case selectTab(Int)   // 1...9 (9 = last tab)
}

/// Keyboard shortcuts when Desktab is active:
/// ⌃ + ←/→ (native desktop-switch keys) switch tabs, super + ←/→ switch tabs, super + ⇧ + ←/→ reorder tab,
/// super + 1–9 jump to tab (9 = last tab).
public enum TabHotkeys {
    /// macOS virtual key codes for ANSI top-row digits 1...9.
    public static let digitKeyCodes: [(keyCode: Int64, number: Int)] = [
        (18, 1), (19, 2), (20, 3), (21, 4), (23, 5), (22, 6), (26, 7), (28, 8), (25, 9),
    ]

    /// Native macOS ⌃← / ⌃→ (normally switch desktops) switch window tabs while Desktab is active.
    public static func ctrlArrow(keyCode: Int64, flags: UInt64) -> TabAction? {
        guard flags & Hotkeys.relevant == Hotkeys.control else { return nil }
        switch keyCode {
        case Hotkeys.left: return .select(.left)
        case Hotkeys.right: return .select(.right)
        default: return nil
        }
    }

    public static func action(keyCode: Int64, flags: UInt64, superKey: UInt64) -> TabAction? {
        if let ctrl = ctrlArrow(keyCode: keyCode, flags: flags) { return ctrl }
        guard superKey != 0 else { return nil }
        let held = flags & Hotkeys.relevant
        guard held & superKey == superKey else { return nil }
        let extra = held & ~superKey

        if extra == 0, let digit = digitKeyCodes.first(where: { $0.keyCode == keyCode })?.number {
            return .selectTab(digit)
        }
        let side: TabSide
        switch keyCode {
        case Hotkeys.left: side = .left
        case Hotkeys.right: side = .right
        default: return nil
        }
        switch extra {
        case 0: return .select(side)
        case Hotkeys.shift where superKey & Hotkeys.shift == 0: return .swap(side)
        default: return nil
        }
    }
}

/// Keyboard actions when the Desktab tab bar itself is the active (key) window.
public enum TabBarKeyAction: Equatable, Sendable {
    case select(TabSide)
    case swap(TabSide)
    case selectTab(Int)
    case activate
    case dismiss
}

public enum TabBarKeys {
    public static func action(keyCode: Int64, flags: UInt64) -> TabBarKeyAction? {
        let held = flags & Hotkeys.relevant
        if held == 0, let digit = TabHotkeys.digitKeyCodes.first(where: { $0.keyCode == keyCode })?.number {
            return .selectTab(digit)
        }
        switch keyCode {
        case Hotkeys.left:
            return held == 0 ? .select(.left) : held == Hotkeys.shift ? .swap(.left) : nil
        case Hotkeys.right:
            return held == 0 ? .select(.right) : held == Hotkeys.shift ? .swap(.right) : nil
        case Hotkeys.returnKey, Hotkeys.enterKey, Hotkeys.spaceKey:
            return held == 0 ? .activate : nil
        case Hotkeys.escapeKey:
            return held == 0 ? .dismiss : nil
        default:
            return nil
        }
    }
}

/// Converts a multi-finger horizontal swipe (`SwipeEvent`) into a single tab-switch step per gesture.
/// Fingers moving right (+dx) move to the left tab; fingers moving left (-dx) move right.
public struct TabSwipeSwitcher: Sendable {
    public var distanceThreshold: CGFloat
    public var velocityThreshold: CGFloat

    private var active = false
    private var triggered = false
    private var accumulatedDX: CGFloat = 0

    public init(distanceThreshold: CGFloat = 24, velocityThreshold: CGFloat = 140) {
        self.distanceThreshold = distanceThreshold
        self.velocityThreshold = velocityThreshold
    }

    public mutating func feed(_ event: SwipeEvent) -> TabSide? {
        switch event {
        case .began:
            active = true
            triggered = false
            accumulatedDX = 0
            return nil
        case .moved(let dx):
            guard active, !triggered else { return nil }
            accumulatedDX += dx
            if abs(accumulatedDX) >= distanceThreshold {
                triggered = true
                return accumulatedDX > 0 ? .left : .right
            }
            return nil
        case .ended(let velocity):
            defer { reset() }
            guard active, !triggered else { return nil }
            if abs(velocity) >= velocityThreshold {
                return velocity > 0 ? .left : .right
            }
            if abs(accumulatedDX) >= distanceThreshold * 0.5 {
                return accumulatedDX > 0 ? .left : .right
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
        accumulatedDX = 0
    }
}

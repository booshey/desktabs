import AppKit
import DesktabCore
import QuartzCore

/// State for one window tab in the Desktab tab bar.
struct TabBarItemState {
    let id: UInt32
    let title: String
    let appName: String
    let tabLabel: String
    let appIcon: NSImage?
    let isActive: Bool
}

/// Snapshot of one display's Desktab group.
struct TabBarDisplayState {
    let display: Display
    let position: TabBarPosition
    let parentFrame: CGRect       // AX coordinates of the Liquid Glass parent window
    let barFrame: CGRect          // AX coordinates of the floating tab strip band inside parentFrame
    let contentFrame: CGRect      // AX coordinates of the padded window area inside parentFrame
    let items: [TabBarItemState]
}

/// Manages one Liquid Glass parent backdrop + floating pill tab bar per display, plus one shared hover preview card.
@MainActor
final class TabBarController {
    var onSelectWindow: ((UInt32, UInt32) -> Void)?
    var onCloseWindow: ((UInt32, UInt32) -> Void)?
    var onReorderWindow: ((UInt32, Int, UInt32) -> Void)?
    var onKeyAction: ((TabBarKeyAction, UInt32) -> Void)?
    var titleLookup: ((UInt32) -> String?)?

    var accentColor: NSColor = .systemBlue {
        didSet {
            guard accentColor != oldValue else { return }
            for panel in panels.values { panel.accentColor = accentColor }
        }
    }

    private let previews = WindowThumbnailStore()
    private var backdrops: [UInt32: DesktabBackdropPanel] = [:]
    private var panels: [UInt32: DesktabBarPanel] = [:]
    private let previewPanel = WindowPreviewPanel()
    private var states: [UInt32: TabBarDisplayState] = [:]

    private struct HoverTarget: Equatable {
        let displayID: UInt32
        let windowID: UInt32
    }
    private var hovered: HoverTarget?
    private var showPreviewWork: DispatchWorkItem?
    private var hidePreviewWork: DispatchWorkItem?
    private var isDragging = false

    func update(displays: [UInt32: TabBarDisplayState]) {
        states = displays
        let activeDisplayIDs = Set(displays.keys)
        let activeWindowIDs = Set(displays.values.flatMap { $0.items.map(\.id) })

        for id in Array(backdrops.keys) where !activeDisplayIDs.contains(id) {
            backdrops.removeValue(forKey: id)?.orderOut(nil)
        }
        for id in Array(panels.keys) where !activeDisplayIDs.contains(id) {
            if let panel = panels.removeValue(forKey: id) {
                panel.cancelDragIfNeeded()
                panel.orderOut(nil)
            }
        }

        if displays.isEmpty {
            hideAll()
            return
        }

        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        for (displayID, state) in displays {
            let activeID = state.items.first(where: \.isActive)?.id
            let backdrop = backdrops[displayID] ?? makeBackdrop(for: displayID)
            backdrop.apply(parentFrameAX: state.parentFrame, activeWindowID: activeID, primaryHeight: primaryHeight)

            let panel = panels[displayID] ?? makePanel(for: displayID)
            panel.accentColor = accentColor
            panel.apply(state: state, primaryHeight: primaryHeight)
            if !panel.isVisible { panel.orderFrontRegardless() }
        }

        if let hovered, !activeWindowIDs.contains(hovered.windowID) {
            dismissPreview(animated: false)
        }
        previews.prune(keeping: activeWindowIDs)
    }

    func hidePreview() {
        dismissPreview(animated: false)
    }

    func hideAll() {
        isDragging = false
        dismissPreview(animated: false)
        for backdrop in backdrops.values { backdrop.orderOut(nil) }
        backdrops.removeAll()
        for panel in panels.values {
            panel.cancelDragIfNeeded()
            panel.orderOut(nil)
        }
        panels.removeAll()
        states.removeAll()
        previews.clear()
    }

    // MARK: - Panel creation

    private func makeBackdrop(for displayID: UInt32) -> DesktabBackdropPanel {
        let backdrop = DesktabBackdropPanel()
        backdrops[displayID] = backdrop
        return backdrop
    }

    private func makePanel(for displayID: UInt32) -> DesktabBarPanel {
        let panel = DesktabBarPanel(displayID: displayID)
        panel.accentColor = accentColor
        panel.onSelect = { [weak self] windowID in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onSelectWindow?(windowID, displayID)
        }
        panel.onClose = { [weak self] windowID in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onCloseWindow?(windowID, displayID)
        }
        panel.onHoverEnter = { [weak self] windowID, anchorAX in
            self?.handleHoverEnter(displayID: displayID, windowID: windowID, anchorAX: anchorAX)
        }
        panel.onHoverExit = { [weak self] windowID in
            self?.handleHoverExit(displayID: displayID, windowID: windowID)
        }
        panel.onBarMouseExited = { [weak self] in
            self?.handleBarExited(displayID: displayID)
        }
        panel.onDragBegan = { [weak self] in
            guard let self else { return }
            self.isDragging = true
            self.dismissPreview(animated: false)
        }
        panel.onDragEnded = { [weak self] windowID, destinationIndex in
            guard let self else { return }
            self.isDragging = false
            if let destinationIndex {
                self.onReorderWindow?(windowID, destinationIndex, displayID)
            }
        }
        panel.onKeyAction = { [weak self] action in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onKeyAction?(action, displayID)
        }
        panels[displayID] = panel
        return panel
    }

    // MARK: - Hover preview orchestration

    private func handleHoverEnter(displayID: UInt32, windowID: UInt32, anchorAX: CGRect) {
        guard !isDragging else { return }
        hidePreviewWork?.cancel(); hidePreviewWork = nil
        let target = HoverTarget(displayID: displayID, windowID: windowID)
        let alreadyShowing = previewPanel.isVisible
        hovered = target

        previews.refreshPreview(for: windowID, staleAfter: 1.2) { [weak self] capturedID, image in
            guard let self else { return }
            if self.hovered?.windowID == capturedID, self.previewPanel.isVisible {
                self.previewPanel.updateImage(image)
            }
        }

        showPreviewWork?.cancel()
        if alreadyShowing {
            presentPreview(for: target, anchorAX: anchorAX, animateMove: true)
        } else {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.hovered == target else { return }
                    self.presentPreview(for: target, anchorAX: anchorAX, animateMove: false)
                }
            }
            showPreviewWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
        }
    }

    private func handleHoverExit(displayID: UInt32, windowID: UInt32) {
        let target = HoverTarget(displayID: displayID, windowID: windowID)
        guard hovered == target else { return }
        scheduleDismissPreview()
    }

    private func handleBarExited(displayID: UInt32) {
        guard hovered?.displayID == displayID else { return }
        scheduleDismissPreview()
    }

    private func scheduleDismissPreview() {
        showPreviewWork?.cancel(); showPreviewWork = nil
        hidePreviewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.dismissPreview(animated: true) }
        }
        hidePreviewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func dismissPreview(animated: Bool) {
        showPreviewWork?.cancel(); showPreviewWork = nil
        hidePreviewWork?.cancel(); hidePreviewWork = nil
        hovered = nil
        previewPanel.hide(animated: animated)
    }

    private func presentPreview(for target: HoverTarget, anchorAX: CGRect, animateMove: Bool) {
        guard let state = states[target.displayID],
              let item = state.items.first(where: { $0.id == target.windowID }),
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        let liveTitle = titleLookup?(item.id)
        let title = (liveTitle?.isEmpty == false ? liveTitle! : item.title)
        let image = previews.preview(for: item.id)
        previewPanel.show(
            title: title,
            appName: item.appName,
            appIcon: item.appIcon,
            windowSize: state.contentFrame.size,
            image: image,
            hasScreenRecording: WindowThumbnailStore.hasScreenRecordingAccess,
            anchorAX: anchorAX,
            barPosition: state.position,
            barFrameAX: state.barFrame,
            visibleFrameAX: state.display.visibleFrame,
            primaryHeight: primaryHeight,
            animateMove: animateMove
        )
    }
}

// MARK: - Liquid Glass parent window backdrop

@MainActor
private final class DesktabBackdropPanel: NSPanel {
    static let cornerRadius: CGFloat = 18

    private let surfaceView: NSView
    private var activeWindowID: UInt32?
    private var reorderWork: DispatchWorkItem?

    init() {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = Self.cornerRadius
            glass.autoresizingMask = [.width, .height]
            surfaceView = glass
        } else {
            let fx = NSVisualEffectView()
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.autoresizingMask = [.width, .height]
            fx.wantsLayer = true
            fx.layer?.cornerRadius = Self.cornerRadius
            fx.layer?.masksToBounds = true
            fx.layer?.borderWidth = 1
            fx.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            surfaceView = fx
        }

        super.init(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        // Sits immediately behind the active window and in front of stacked background windows (blurring them).
        level = .normal
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false

        let root = NSView()
        root.wantsLayer = true
        root.addSubview(surfaceView)
        contentView = root
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func mouseDown(with event: NSEvent) {
        orderBehindActive()
    }

    func apply(parentFrameAX: CGRect, activeWindowID: UInt32?, primaryHeight: CGFloat) {
        self.activeWindowID = activeWindowID
        let targetCocoa = cocoaRect(fromAX: parentFrameAX, primaryHeight: primaryHeight)
        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        let bounds = CGRect(origin: .zero, size: targetCocoa.size)
        contentView?.frame = bounds
        surfaceView.frame = bounds
        orderBehindActive()
        reorderWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.orderBehindActive() }
        }
        reorderWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func orderBehindActive() {
        if !isVisible { orderBack(nil) }
        if let activeWindowID {
            order(.below, relativeTo: Int(activeWindowID))
        } else {
            orderBack(nil)
        }
    }
}

// MARK: - Transparent floating tab overlay

@MainActor
private final class DesktabBarPanel: NSPanel {
    let displayID: UInt32
    var onSelect: ((UInt32) -> Void)?
    var onClose: ((UInt32) -> Void)?
    var onHoverEnter: ((UInt32, CGRect) -> Void)?
    var onHoverExit: ((UInt32) -> Void)?
    var onBarMouseExited: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((UInt32, Int?) -> Void)?
    var onKeyAction: ((TabBarKeyAction) -> Void)?

    var accentColor: NSColor = .systemBlue {
        didSet {
            for tab in tabs.values { tab.accentColor = accentColor }
        }
    }

    private struct DragState {
        let windowID: UInt32
        let originalIndex: Int
        let restingFrames: [TabItemFrame]
        let grabOffsetX: CGFloat
        var targetIndex: Int
    }

    private let scrollView = NSScrollView()
    private let documentView = DesktabFlippedDocumentView()
    private var tabs: [UInt32: DesktabTabView] = [:]
    private var currentFrames: [TabItemFrame] = []
    private var position: TabBarPosition = .top
    private var drag: DragState?
    private var settlingID: UInt32?
    private var cursorPushed = false
    private var lastScrolledActiveID: UInt32?

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init(contentRect: CGRect(x: 0, y: 0, width: 800, height: TabBarLayout.defaultBarHeight),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        documentView.onBackgroundMouseDown = { [weak self] in self?.activateBar() }
        scrollView.documentView = documentView

        let root = DesktabBarRootView()
        root.onMouseExited = { [weak self] in self?.onBarMouseExited?() }
        root.onBackgroundMouseDown = { [weak self] in self?.activateBar() }
        root.addSubview(scrollView)
        contentView = root
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func activateBar() {
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }

    override func becomeKey() {
        super.becomeKey()
        for tab in tabs.values { tab.isBarKey = true }
    }

    override func resignKey() {
        super.resignKey()
        for tab in tabs.values { tab.isBarKey = false }
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var rawFlags: UInt64 = 0
        if mods.contains(.control) { rawFlags |= Hotkeys.control }
        if mods.contains(.option) { rawFlags |= Hotkeys.option }
        if mods.contains(.shift) { rawFlags |= Hotkeys.shift }
        if mods.contains(.command) { rawFlags |= Hotkeys.command }
        if let action = TabBarKeys.action(keyCode: Int64(event.keyCode), flags: rawFlags) {
            onKeyAction?(action)
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onKeyAction?(.dismiss)
    }

    func apply(state: TabBarDisplayState, primaryHeight: CGFloat) {
        guard drag == nil else { return }
        position = state.position
        let ids = state.items.map(\.id)
        let computed = TabBarLayout.compute(ids: ids, in: state.barFrame, position: state.position)
        currentFrames = computed.tabFrames
        let targetCocoa = cocoaRect(fromAX: computed.panelFrame, primaryHeight: primaryHeight)

        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        let bounds = CGRect(origin: .zero, size: targetCocoa.size)
        contentView?.frame = bounds
        scrollView.frame = bounds
        documentView.frame = CGRect(x: 0, y: 0, width: max(computed.contentWidth, bounds.width), height: bounds.height)

        let itemByID = Dictionary(uniqueKeysWithValues: state.items.map { ($0.id, $0) })
        let liveIDs = Set(ids)
        for id in Array(tabs.keys) where !liveIDs.contains(id) {
            tabs.removeValue(forKey: id)?.removeFromSuperview()
        }

        var activeFrame: CGRect?
        var currentActiveID: UInt32?
        let droppedID = settlingID
        settlingID = nil
        for placement in computed.tabFrames {
            guard let item = itemByID[placement.id] else { continue }
            let tab = tabs[item.id] ?? makeTab(for: item.id)
            tab.accentColor = accentColor
            tab.isBarKey = isKeyWindow
            if item.id == droppedID && tab.frame != placement.frame {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    tab.animator().frame = placement.frame
                }
            } else {
                tab.frame = placement.frame
            }
            tab.configure(item: item)
            if item.isActive {
                activeFrame = placement.frame
                currentActiveID = item.id
            }
        }

        if computed.scrolls, let activeFrame, currentActiveID != lastScrolledActiveID {
            documentView.scrollToVisible(activeFrame.insetBy(dx: -20, dy: 0))
        }
        lastScrolledActiveID = currentActiveID
    }

    func cancelDragIfNeeded() {
        guard let d = drag else { return }
        drag = nil
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
        tabs[d.windowID]?.endDragVisuals()
        for item in d.restingFrames {
            tabs[item.id]?.frame = item.frame
        }
    }

    private func makeTab(for windowID: UInt32) -> DesktabTabView {
        let tab = DesktabTabView(windowID: windowID)
        tab.accentColor = accentColor
        tab.isBarKey = isKeyWindow
        tab.onClick = { [weak self] id in self?.onSelect?(id) }
        tab.onClose = { [weak self] id in self?.onClose?(id) }
        tab.onHoverEnter = { [weak self, weak tab] id in
            guard let self, self.drag == nil, let tab, let anchor = self.anchorRectAX(for: tab) else { return }
            self.onHoverEnter?(id, anchor)
        }
        tab.onHoverExit = { [weak self] id in
            guard let self, self.drag == nil else { return }
            self.onHoverExit?(id)
        }
        tab.onDragBegan = { [weak self] id, grabOffsetX in
            self?.handleDragBegan(windowID: id, grabOffsetX: grabOffsetX) ?? false
        }
        tab.onDragMoved = { [weak self] id, pointerDocX in
            self?.handleDragMoved(windowID: id, pointerDocX: pointerDocX)
        }
        tab.onDragEnded = { [weak self] id in
            self?.handleDragEnded(windowID: id)
        }
        documentView.addSubview(tab)
        tabs[windowID] = tab
        return tab
    }

    private func handleDragBegan(windowID: UInt32, grabOffsetX: CGFloat) -> Bool {
        guard currentFrames.count > 1,
              let originalIndex = currentFrames.firstIndex(where: { $0.id == windowID }),
              let tab = tabs[windowID] else { return false }
        drag = DragState(
            windowID: windowID,
            originalIndex: originalIndex,
            restingFrames: currentFrames,
            grabOffsetX: grabOffsetX,
            targetIndex: originalIndex
        )
        documentView.addSubview(tab, positioned: .above, relativeTo: nil)
        if !cursorPushed { NSCursor.closedHand.push(); cursorPushed = true }
        onDragBegan?()
        return true
    }

    private func handleDragMoved(windowID: UInt32, pointerDocX: CGFloat) {
        guard var d = drag, d.windowID == windowID, let tab = tabs[windowID] else { return }
        let minX = TabBarLayout.horizontalInset - 4
        let maxX = max(minX, documentView.bounds.width - TabBarLayout.horizontalInset - tab.frame.width + 4)
        tab.frame.origin.x = min(max(pointerDocX - d.grabOffsetX, minX), maxX)

        if documentView.bounds.width > scrollView.bounds.width {
            documentView.scrollToVisible(tab.frame.insetBy(dx: -24, dy: 0))
        }

        guard let newTarget = TabBarLayout.dropIndex(forMidX: tab.frame.midX,
                                                     restingFrames: d.restingFrames,
                                                     draggingID: windowID),
              newTarget != d.targetIndex else { return }
        d.targetIndex = newTarget
        drag = d
        let reordered = TabBarLayout.reorderedFrames(from: d.restingFrames, draggingID: windowID, targetIndex: newTarget)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for item in reordered where item.id != windowID {
                tabs[item.id]?.animator().frame = item.frame
            }
        }
    }

    private func handleDragEnded(windowID: UInt32) {
        guard let d = drag, d.windowID == windowID else { return }
        drag = nil
        if cursorPushed { NSCursor.pop(); cursorPushed = false }

        let reordered = TabBarLayout.reorderedFrames(from: d.restingFrames, draggingID: windowID, targetIndex: d.targetIndex)
        currentFrames = reordered
        let destination = d.targetIndex != d.originalIndex ? d.targetIndex : nil
        if destination != nil {
            settlingID = windowID
        } else if let settled = reordered.first(where: { $0.id == windowID }) {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                tabs[windowID]?.animator().frame = settled.frame
            }
        }
        onDragEnded?(windowID, destination)
    }

    private func anchorRectAX(for tab: NSView) -> CGRect? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let inWindow = tab.convert(tab.bounds, to: nil)
        let inScreenCocoa = convertToScreen(inWindow)
        return Displays.axRect(fromCocoa: inScreenCocoa, primaryHeight: primaryHeight)
    }
}

private final class DesktabFlippedDocumentView: NSView {
    var onBackgroundMouseDown: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onBackgroundMouseDown?() }
}

private final class DesktabBarRootView: NSView {
    var onMouseExited: (() -> Void)?
    var onBackgroundMouseDown: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onBackgroundMouseDown?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onMouseExited?()
    }
}

// MARK: - Floating pill tab view

@MainActor
private final class DesktabTabView: NSView {
    let windowID: UInt32
    var onClick: ((UInt32) -> Void)?
    var onClose: ((UInt32) -> Void)?
    var onHoverEnter: ((UInt32) -> Void)?
    var onHoverExit: ((UInt32) -> Void)?
    var onDragBegan: ((UInt32, CGFloat) -> Bool)?
    var onDragMoved: ((UInt32, CGFloat) -> Void)?
    var onDragEnded: ((UInt32) -> Void)?

    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    var isBarKey: Bool = false { didSet { if isBarKey != oldValue { updateAppearance() } } }

    private static let dragThreshold: CGFloat = 5
    private static let closeSize: CGFloat = 18

    private let cardView = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closePill = NSView()
    private let closeIconView = NSImageView()

    private var isActiveTab = false
    private var isHovered = false
    private var isCloseHovered = false
    private var isPressed = false
    private var isClosePressed = false
    private var isDraggingTab = false
    private var dragStartDocX: CGFloat = 0
    private var dragStartTabMinX: CGFloat = 0
    private var tracking: NSTrackingArea?

    init(windowID: UInt32) {
        self.windowID = windowID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 11
        cardView.layer?.masksToBounds = true
        addSubview(cardView)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        cardView.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        cardView.addSubview(titleLabel)

        closePill.wantsLayer = true
        closePill.layer?.cornerRadius = Self.closeSize / 2
        closePill.layer?.masksToBounds = true
        cardView.addSubview(closePill)

        closeIconView.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Window")
        closeIconView.symbolConfiguration = .init(pointSize: 8.5, weight: .semibold)
        closeIconView.contentTintColor = .secondaryLabelColor
        closeIconView.imageAlignment = .alignCenter
        closePill.addSubview(closeIconView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private var shouldShowClose: Bool {
        !isDraggingTab && (isHovered || (isActiveTab && bounds.width >= 110))
    }

    private var closeRectInSelf: CGRect {
        let size = Self.closeSize
        return CGRect(x: bounds.width - 7 - size,
                      y: ((bounds.height - size) / 2).rounded(),
                      width: size, height: size)
    }

    override func layout() {
        super.layout()
        let cardRect = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardView.frame = cardRect

        let iconSize: CGFloat = 16
        let leftPad: CGFloat = 9
        let gap: CGFloat = 7
        iconView.frame = CGRect(x: leftPad,
                                y: ((cardRect.height - iconSize) / 2).rounded(),
                                width: iconSize, height: iconSize)

        let closeVisible = shouldShowClose
        let closeSize = Self.closeSize
        let closeX = cardRect.width - 7 - closeSize
        closePill.frame = CGRect(x: closeX,
                                 y: ((cardRect.height - closeSize) / 2).rounded(),
                                 width: closeSize, height: closeSize)
        closeIconView.frame = closePill.bounds
        closePill.isHidden = !closeVisible

        let labelX = leftPad + iconSize + gap
        let rightReserve: CGFloat = closeVisible ? (cardRect.width - closeX + 4) : 10
        let labelWidth = max(12, cardRect.width - labelX - rightReserve)
        let labelHeight: CGFloat = 15
        titleLabel.frame = CGRect(x: labelX,
                                  y: ((cardRect.height - labelHeight) / 2).rounded() + 0.5,
                                  width: labelWidth, height: labelHeight)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    func configure(item: TabBarItemState) {
        isActiveTab = item.isActive
        iconView.image = item.appIcon
        titleLabel.stringValue = item.tabLabel
        setAccessibilityLabel(item.title.isEmpty ? item.tabLabel : "\(item.tabLabel) — \(item.title)")
        updateAppearance()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    func endDragVisuals() {
        isDraggingTab = false
        isPressed = false
        isClosePressed = false
        updateAppearance()
        needsLayout = true
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.10)
            if isDraggingTab {
                cardView.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.24)
                    : NSColor.white.withAlphaComponent(0.92)).cgColor
                cardView.layer?.borderWidth = 1
                cardView.layer?.borderColor = accentColor.withAlphaComponent(0.85).cgColor
                layer?.shadowColor = NSColor.black.cgColor
                layer?.shadowOpacity = isDark ? 0.35 : 0.16
                layer?.shadowRadius = 7
                layer?.shadowOffset = CGSize(width: 0, height: -2)
                titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
                iconView.alphaValue = 1.0
                titleLabel.alphaValue = 1.0
            } else if isActiveTab {
                cardView.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.15 : 0.21)
                    : NSColor.white.withAlphaComponent(isPressed ? 0.72 : 0.84)).cgColor
                cardView.layer?.borderWidth = isBarKey ? 1.5 : 0.5
                cardView.layer?.borderColor = isBarKey
                    ? accentColor.withAlphaComponent(0.9).cgColor
                    : (isDark ? NSColor.white.withAlphaComponent(0.24) : NSColor.black.withAlphaComponent(0.08)).cgColor
                layer?.shadowColor = NSColor.black.cgColor
                layer?.shadowOpacity = isDark ? 0.28 : 0.10
                layer?.shadowRadius = isDark ? 4 : 3
                layer?.shadowOffset = CGSize(width: 0, height: -1)
                titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
                iconView.alphaValue = 1.0
                titleLabel.alphaValue = 1.0
            } else if isHovered {
                cardView.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.13 : 0.10)
                    : NSColor.white.withAlphaComponent(isPressed ? 0.36 : 0.48)).cgColor
                cardView.layer?.borderWidth = 0.5
                cardView.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.12)
                    : NSColor.black.withAlphaComponent(0.06)).cgColor
                layer?.shadowOpacity = 0
                titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
                iconView.alphaValue = 0.96
                titleLabel.alphaValue = 0.94
            } else {
                cardView.layer?.backgroundColor = NSColor.clear.cgColor
                cardView.layer?.borderWidth = 0
                layer?.shadowOpacity = 0
                titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
                iconView.alphaValue = 0.80
                titleLabel.alphaValue = 0.78
            }

            if isClosePressed {
                closePill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.24)
                    : NSColor.black.withAlphaComponent(0.16)).cgColor
                closeIconView.contentTintColor = .labelColor
            } else if isCloseHovered {
                closePill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.09)).cgColor
                closeIconView.contentTintColor = .labelColor
            } else {
                closePill.layer?.backgroundColor = NSColor.clear.cgColor
                closeIconView.contentTintColor = .secondaryLabelColor
            }
            CATransaction.commit()
        }
    }

    private func isOverClose(_ event: NSEvent) -> Bool {
        guard shouldShowClose else { return false }
        let p = convert(event.locationInWindow, from: nil)
        return closeRectInSelf.insetBy(dx: -2, dy: -2).contains(p)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        isCloseHovered = isOverClose(event)
        updateAppearance()
        needsLayout = true
        if !isDraggingTab { onHoverEnter?(windowID) }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let overClose = isOverClose(event)
        if overClose != isCloseHovered {
            isCloseHovered = overClose
            updateAppearance()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        isCloseHovered = false
        if !isDraggingTab {
            isPressed = false
            isClosePressed = false
            onHoverExit?(windowID)
        }
        updateAppearance()
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        if isOverClose(event) {
            isClosePressed = true
            isPressed = false
            updateAppearance()
            return
        }
        isPressed = true
        isClosePressed = false
        isDraggingTab = false
        if let superview {
            dragStartDocX = superview.convert(event.locationInWindow, from: nil).x
            dragStartTabMinX = frame.minX
        }
        updateAppearance()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isClosePressed, isPressed, let superview else { return }
        let docX = superview.convert(event.locationInWindow, from: nil).x
        if !isDraggingTab {
            guard abs(docX - dragStartDocX) >= Self.dragThreshold else { return }
            let grabOffset = dragStartDocX - dragStartTabMinX
            guard onDragBegan?(windowID, grabOffset) == true else { return }
            isDraggingTab = true
            isCloseHovered = false
            updateAppearance()
            needsLayout = true
        }
        onDragMoved?(windowID, docX)
    }

    override func mouseUp(with event: NSEvent) {
        if isClosePressed {
            let hitClose = isOverClose(event)
            isClosePressed = false
            updateAppearance()
            if hitClose { onClose?(windowID) }
            return
        }
        if isDraggingTab {
            isDraggingTab = false
            isPressed = false
            updateAppearance()
            needsLayout = true
            onDragEnded?(windowID)
            return
        }
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        let point = convert(event.locationInWindow, from: nil)
        if wasPressed && bounds.contains(point) {
            onClick?(windowID)
        }
    }
}

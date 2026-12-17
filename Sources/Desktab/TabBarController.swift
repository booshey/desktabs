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
    let hasBadge: Bool
    let isActive: Bool
    let isPinned: Bool
    let splitPane: SplitPane?
    let isSplitActive: Bool
}

/// Active or remembered side-by-side split state on one display.
struct TabBarSplitState: Equatable {
    let leftID: UInt32
    let rightID: UInt32
    let ratio: CGFloat
    let dividerFrame: CGRect      // AX coordinates of the gap between left and right panes
    let isActive: Bool
}

/// Pending split-view picker shown in the right half while choosing the second window.
struct TabBarSplitPickerState {
    let leftID: UInt32
    let pickerFrame: CGRect       // AX coordinates of the open right pane
    let candidates: [TabBarItemState]
}

/// Snapshot of one display's Desktab group.
struct TabBarDisplayState {
    let display: Display
    let position: TabBarPosition
    let parentFrame: CGRect       // AX coordinates of the Liquid Glass parent window
    let barFrame: CGRect          // AX coordinates of the floating tab strip band inside parentFrame
    let contentFrame: CGRect      // AX coordinates of the padded window area inside parentFrame
    let items: [TabBarItemState]
    let split: TabBarSplitState?
    let splitPicker: TabBarSplitPickerState?
    let backdropAnchorWindowID: UInt32?
}

/// Manages one Liquid Glass parent backdrop + floating pill tab bar + optional split divider/picker per display,
/// plus one shared hover preview card.
@MainActor
final class TabBarController {
    var onSelectWindow: ((UInt32, UInt32) -> Void)?
    var onCloseWindow: ((UInt32, UInt32) -> Void)?
    var onReorderWindow: ((UInt32, Int, UInt32) -> Void)?
    var onKeyAction: ((TabBarKeyAction, UInt32) -> Void)?
    var onToggleSplit: ((UInt32) -> Void)?
    var onBeginSplitPicker: ((UInt32, UInt32) -> Void)?
    var onCompleteSplitPicker: ((UInt32, UInt32) -> Void)?
    var onCancelSplitPicker: ((UInt32) -> Void)?
    var onSplitWindow: ((UInt32, SplitPane, UInt32) -> Void)?
    var onUnsplit: ((UInt32) -> Void)?
    var onSwapSplit: ((UInt32) -> Void)?
    var onResetSplit: ((UInt32) -> Void)?
    var onResizeSplit: ((UInt32, CGFloat, Bool) -> Void)?
    var onOpenApp: ((URL, AppLaunchMode, UInt32) -> Void)?
    var onTogglePin: ((UInt32, UInt32) -> Void)?
    var titleLookup: ((UInt32) -> String?)?

    var accentColor: NSColor = .systemBlue {
        didSet {
            guard accentColor != oldValue else { return }
            for panel in panels.values { panel.accentColor = accentColor }
            for divider in dividers.values { divider.accentColor = accentColor }
            for picker in pickers.values { picker.accentColor = accentColor }
            appPickerPanel.accentColor = accentColor
        }
    }

    private let previews = WindowThumbnailStore()
    private var backdrops: [UInt32: DesktabBackdropPanel] = [:]
    private var panels: [UInt32: DesktabBarPanel] = [:]
    private var dividers: [UInt32: DesktabSplitDividerPanel] = [:]
    private var pickers: [UInt32: DesktabSplitPickerPanel] = [:]
    private let previewPanel = WindowPreviewPanel()
    private let appPickerPanel = AppPickerPanel()
    private var appPickerDisplayID: UInt32?
    private var lastAppPickerDismiss: (displayID: UInt32, time: TimeInterval)?
    private var states: [UInt32: TabBarDisplayState] = [:]

    private struct HoverTarget: Equatable {
        let displayID: UInt32
        let windowID: UInt32
    }
    private var hovered: HoverTarget?
    private var showPreviewWork: DispatchWorkItem?
    private var hidePreviewWork: DispatchWorkItem?
    private var isDragging = false
    private var isContextMenuOpen = false

    init() {
        appPickerPanel.onSelectApp = { [weak self] app, mode in
            guard let self, let displayID = self.appPickerDisplayID else { return }
            self.appPickerDisplayID = nil
            self.panels[displayID]?.isAppPickerOpen = false
            self.onOpenApp?(app.url, mode, displayID)
        }
        appPickerPanel.onSelectTab = { [weak self] windowID, isSplit in
            guard let self, let displayID = self.appPickerDisplayID else { return }
            self.appPickerDisplayID = nil
            self.panels[displayID]?.isAppPickerOpen = false
            if isSplit {
                self.onSplitWindow?(windowID, .right, displayID)
            } else {
                self.onSelectWindow?(windowID, displayID)
            }
        }
        appPickerPanel.onDismiss = { [weak self] in
            guard let self, let displayID = self.appPickerDisplayID else { return }
            self.lastAppPickerDismiss = (displayID, ProcessInfo.processInfo.systemUptime)
            self.appPickerDisplayID = nil
            self.panels[displayID]?.isAppPickerOpen = false
        }
    }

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
        for id in Array(dividers.keys) where !activeDisplayIDs.contains(id) {
            dividers.removeValue(forKey: id)?.orderOut(nil)
        }
        for id in Array(pickers.keys) where !activeDisplayIDs.contains(id) {
            pickers.removeValue(forKey: id)?.orderOut(nil)
        }

        if displays.isEmpty {
            hideAll()
            return
        }

        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        for (displayID, state) in displays {
            let anchorID = state.backdropAnchorWindowID ?? state.items.first(where: \.isActive)?.id
            let backdrop = backdrops[displayID] ?? makeBackdrop(for: displayID)
            backdrop.apply(parentFrameAX: state.parentFrame, activeWindowID: anchorID, primaryHeight: primaryHeight)

            let panel = panels[displayID] ?? makePanel(for: displayID)
            panel.accentColor = accentColor
            panel.apply(state: state, primaryHeight: primaryHeight)
            if !panel.isVisible { panel.orderFrontRegardless() }

            if let split = state.split, split.isActive {
                let divider = dividers[displayID] ?? makeDivider(for: displayID)
                divider.accentColor = accentColor
                divider.apply(dividerFrameAX: split.dividerFrame,
                              contentFrameAX: state.contentFrame,
                              primaryHeight: primaryHeight)
                if !divider.isVisible { divider.orderFrontRegardless() }
            } else if let divider = dividers.removeValue(forKey: displayID) {
                divider.orderOut(nil)
            }

            if let pickerState = state.splitPicker {
                let picker = pickers[displayID] ?? makePicker(for: displayID)
                picker.accentColor = accentColor
                picker.apply(state: pickerState, primaryHeight: primaryHeight)
                if !picker.isVisible { picker.orderFrontRegardless() }
            } else if let picker = pickers.removeValue(forKey: displayID) {
                picker.orderOut(nil)
            }
        }

        if let pickerDisplay = appPickerDisplayID, !activeDisplayIDs.contains(pickerDisplay) {
            dismissAppPicker()
        }

        if !pickers.isEmpty || appPickerPanel.isVisible {
            dismissPreview(animated: false)
        } else if let hovered, !activeWindowIDs.contains(hovered.windowID) {
            dismissPreview(animated: false)
        }
        previews.prune(keeping: activeWindowIDs)
    }

    func hidePreview() {
        dismissPreview(animated: false)
    }

    func hideAll() {
        isDragging = false
        isContextMenuOpen = false
        dismissAppPicker()
        dismissPreview(animated: false)
        for backdrop in backdrops.values { backdrop.orderOut(nil) }
        backdrops.removeAll()
        for panel in panels.values {
            panel.cancelDragIfNeeded()
            panel.orderOut(nil)
        }
        panels.removeAll()
        for divider in dividers.values { divider.orderOut(nil) }
        dividers.removeAll()
        for picker in pickers.values { picker.orderOut(nil) }
        pickers.removeAll()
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
            self.dismissAppPicker()
            self.dismissPreview(animated: false)
            self.onSelectWindow?(windowID, displayID)
        }
        panel.onClose = { [weak self] windowID in
            guard let self else { return }
            self.dismissAppPicker()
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
            self.dismissAppPicker()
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
        panel.onToggleSplit = { [weak self] in
            guard let self else { return }
            self.dismissAppPicker()
            self.dismissPreview(animated: false)
            self.onToggleSplit?(displayID)
        }
        panel.onToggleAppPicker = { [weak self] anchorAX in
            self?.toggleAppPicker(onDisplay: displayID, anchorAX: anchorAX)
        }
        panel.onDoubleClickEmpty = { [weak self] in
            self?.openAppPicker(onDisplay: displayID)
        }
        panel.onTogglePin = { [weak self] windowID in
            guard let self else { return }
            self.dismissAppPicker()
            self.dismissPreview(animated: false)
            self.onTogglePin?(windowID, displayID)
        }
        panel.onBeginSplitPicker = { [weak self] windowID in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onBeginSplitPicker?(windowID, displayID)
        }
        panel.onSplitWindow = { [weak self] windowID, side in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onSplitWindow?(windowID, side, displayID)
        }
        panel.onUnsplit = { [weak self] in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onUnsplit?(displayID)
        }
        panel.onSwapSplit = { [weak self] in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onSwapSplit?(displayID)
        }
        panel.onResetSplit = { [weak self] in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onResetSplit?(displayID)
        }
        panel.onContextMenuWillOpen = { [weak self] in
            guard let self else { return }
            self.isContextMenuOpen = true
            self.dismissAppPicker()
            self.dismissPreview(animated: false)
        }
        panel.onContextMenuDidClose = { [weak self] in
            self?.isContextMenuOpen = false
        }
        panels[displayID] = panel
        return panel
    }

    private func makePicker(for displayID: UInt32) -> DesktabSplitPickerPanel {
        let picker = DesktabSplitPickerPanel(displayID: displayID)
        picker.accentColor = accentColor
        picker.onSelectCandidate = { [weak self] windowID in
            self?.onCompleteSplitPicker?(windowID, displayID)
        }
        picker.onOpenAppForSplit = { [weak self] in
            guard let self, let leftID = self.states[displayID]?.splitPicker?.leftID else { return }
            self.openSplitAppPicker(leftID: leftID, onDisplay: displayID)
        }
        picker.onCancel = { [weak self] in
            self?.onCancelSplitPicker?(displayID)
        }
        pickers[displayID] = picker
        return picker
    }

    private func makeDivider(for displayID: UInt32) -> DesktabSplitDividerPanel {
        let divider = DesktabSplitDividerPanel(displayID: displayID)
        divider.accentColor = accentColor
        divider.onResize = { [weak self] ratio, finished in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onResizeSplit?(displayID, ratio, finished)
        }
        divider.onReset = { [weak self] in
            self?.onResetSplit?(displayID)
        }
        divider.onSwap = { [weak self] in
            self?.onSwapSplit?(displayID)
        }
        divider.onUnsplit = { [weak self] in
            self?.onUnsplit?(displayID)
        }
        dividers[displayID] = divider
        return divider
    }

    // MARK: - New-tab app picker & quick switcher orchestration

    func openAppPicker(onDisplay displayID: UInt32) {
        guard let anchor = panels[displayID]?.newTabAnchorAX else { return }
        toggleAppPicker(onDisplay: displayID, anchorAX: anchor)
    }

    func openQuickSwitcher(onDisplay displayID: UInt32) {
        if appPickerDisplayID == displayID, appPickerPanel.isVisible {
            dismissAppPicker()
            return
        }
        dismissAppPicker()
        dismissPreview(animated: false)
        guard let state = states[displayID],
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        appPickerDisplayID = displayID
        appPickerPanel.accentColor = accentColor
        appPickerPanel.show(
            mode: .quickSwitcher(tabs: state.items),
            anchorAX: nil,
            barPosition: state.position,
            barFrameAX: state.barFrame,
            visibleFrameAX: state.display.visibleFrame,
            primaryHeight: primaryHeight
        )
    }

    private func openSplitAppPicker(leftID: UInt32, onDisplay displayID: UInt32) {
        dismissAppPicker()
        dismissPreview(animated: false)
        guard let state = states[displayID],
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        let pickerFrame = state.splitPicker?.pickerFrame ?? state.contentFrame
        let anchor = CGRect(x: pickerFrame.midX - 1, y: state.barFrame.minY, width: 2, height: state.barFrame.height)
        appPickerDisplayID = displayID
        appPickerPanel.accentColor = accentColor
        appPickerPanel.show(
            mode: .splitLaunch(leftID: leftID),
            anchorAX: anchor,
            barPosition: state.position,
            barFrameAX: state.barFrame,
            visibleFrameAX: state.display.visibleFrame,
            primaryHeight: primaryHeight
        )
    }

    private func toggleAppPicker(onDisplay displayID: UInt32, anchorAX: CGRect) {
        if appPickerDisplayID == displayID, appPickerPanel.isVisible {
            dismissAppPicker()
            return
        }
        if let recent = lastAppPickerDismiss,
           recent.displayID == displayID,
           ProcessInfo.processInfo.systemUptime - recent.time < 0.2 {
            lastAppPickerDismiss = nil
            return
        }
        dismissAppPicker()
        dismissPreview(animated: false)
        guard let state = states[displayID],
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        appPickerDisplayID = displayID
        panels[displayID]?.isAppPickerOpen = true
        appPickerPanel.accentColor = accentColor
        appPickerPanel.show(
            mode: .newTab,
            anchorAX: anchorAX,
            barPosition: state.position,
            barFrameAX: state.barFrame,
            visibleFrameAX: state.display.visibleFrame,
            primaryHeight: primaryHeight
        )
    }

    private func dismissAppPicker() {
        if let displayID = appPickerDisplayID {
            panels[displayID]?.isAppPickerOpen = false
            appPickerDisplayID = nil
        }
        appPickerPanel.hide(notify: false)
    }

    // MARK: - Hover preview orchestration

    private func handleHoverEnter(displayID: UInt32, windowID: UInt32, anchorAX: CGRect) {
        guard !isDragging, !isContextMenuOpen, pickers.isEmpty, !appPickerPanel.isVisible else { return }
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
    var onToggleSplit: (() -> Void)?
    var onToggleAppPicker: ((CGRect) -> Void)?
    var onDoubleClickEmpty: (() -> Void)?
    var onTogglePin: ((UInt32) -> Void)?
    var onBeginSplitPicker: ((UInt32) -> Void)?
    var onSplitWindow: ((UInt32, SplitPane) -> Void)?
    var onUnsplit: (() -> Void)?
    var onSwapSplit: (() -> Void)?
    var onResetSplit: (() -> Void)?
    var onContextMenuWillOpen: (() -> Void)?
    var onContextMenuDidClose: (() -> Void)?

    var isAppPickerOpen: Bool = false {
        didSet { newTabButton.isPickerOpen = isAppPickerOpen }
    }

    var accentColor: NSColor = .systemBlue {
        didSet {
            for tab in tabs.values { tab.accentColor = accentColor }
            newTabButton.accentColor = accentColor
            splitButton.accentColor = accentColor
            updateSplitGroupBackdropAppearance()
        }
    }

    private struct DragState {
        let windowID: UInt32
        let originalIndex: Int
        let restingFrames: [TabItemFrame]
        let grabOffset: CGFloat
        var targetIndex: Int
    }

    private let scrollContainer = NSView()
    private let overflowFadeMask = CAGradientLayer()
    private let scrollView = NSScrollView()
    private let documentView = DesktabFlippedDocumentView()
    private let splitGroupBackdrop = NSView()
    private let splitGroupDivider = NSView()
    private let newTabButton = DesktabNewTabButton()
    private let splitButton = DesktabSplitButton()
    private var tabs: [UInt32: DesktabTabView] = [:]
    private var currentFrames: [TabItemFrame] = []
    private var currentPinnedIDs: Set<UInt32> = []
    private var currentSplit: TabBarSplitState?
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

        scrollContainer.wantsLayer = true
        overflowFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        overflowFadeMask.endPoint = CGPoint(x: 1, y: 0.5)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollClipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        splitGroupBackdrop.wantsLayer = true
        splitGroupBackdrop.layer?.cornerRadius = 15
        splitGroupBackdrop.isHidden = true
        splitGroupDivider.wantsLayer = true
        splitGroupDivider.layer?.cornerRadius = 0.5
        splitGroupBackdrop.addSubview(splitGroupDivider)
        documentView.addSubview(splitGroupBackdrop)

        documentView.onBackgroundMouseDown = { [weak self] in self?.activateBar() }
        documentView.onDoubleClick = { [weak self] in self?.onDoubleClickEmpty?() }
        scrollView.documentView = documentView
        scrollContainer.addSubview(scrollView)

        newTabButton.onClick = { [weak self] in
            guard let self, let anchor = self.anchorRectAX(for: self.newTabButton) else { return }
            self.onToggleAppPicker?(anchor)
        }
        newTabButton.toolTip = "Open App in New Tab"

        splitButton.onClick = { [weak self] in self?.onToggleSplit?() }
        splitButton.isHidden = true

        let root = DesktabBarRootView()
        root.onMouseExited = { [weak self] in self?.onBarMouseExited?() }
        root.onBackgroundMouseDown = { [weak self] in self?.activateBar() }
        root.onDoubleClick = { [weak self] in self?.onDoubleClickEmpty?() }
        root.addSubview(scrollContainer)
        root.addSubview(newTabButton)
        root.addSubview(splitButton)
        contentView = root
    }

    var newTabAnchorAX: CGRect? {
        anchorRectAX(for: newTabButton)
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
        currentSplit = state.split
        let isVertical = state.position.isVertical
        scrollView.horizontalScrollElasticity = isVertical ? .none : .allowed
        scrollView.verticalScrollElasticity = isVertical ? .allowed : .none

        let ids = state.items.map(\.id)
        let pinnedIDs = Set(state.items.filter(\.isPinned).map(\.id))
        currentPinnedIDs = pinnedIDs
        let canSplit = ids.count >= 2
        let splitReservedWidth: CGFloat = canSplit ? TabBarLayout.splitButtonWidth : 0
        let trailingSize: CGFloat = isVertical
            ? TabBarLayout.verticalFooterHeight
            : TabBarLayout.newTabButtonWidth + splitReservedWidth
        let computed = TabBarLayout.compute(ids: ids, in: state.barFrame, position: state.position,
                                            trailingAccessoryWidth: trailingSize,
                                            pinnedIDs: pinnedIDs)
        currentFrames = computed.tabFrames
        let targetCocoa = cocoaRect(fromAX: computed.panelFrame, primaryHeight: primaryHeight)

        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        let bounds = CGRect(origin: .zero, size: targetCocoa.size)
        contentView?.frame = bounds
        if isVertical {
            let scrollHeight = max(0, bounds.height - trailingSize)
            scrollContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: scrollHeight)
            scrollView.frame = scrollContainer.bounds
            documentView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(computed.contentHeight, scrollHeight))
        } else {
            let scrollWidth = max(0, bounds.width - trailingSize)
            scrollContainer.frame = CGRect(x: 0, y: 0, width: scrollWidth, height: bounds.height)
            scrollView.frame = scrollContainer.bounds
            documentView.frame = CGRect(x: 0, y: 0, width: max(computed.contentWidth, scrollWidth), height: bounds.height)
        }

        newTabButton.frame = TabBarLayout.newTabButtonFrame(
            in: bounds.size,
            tabFrames: computed.tabFrames,
            scrolls: computed.scrolls,
            position: state.position,
            trailingReservedWidth: splitReservedWidth
        )
        newTabButton.accentColor = accentColor
        newTabButton.isPickerOpen = isAppPickerOpen

        splitButton.isHidden = !canSplit
        if canSplit {
            splitButton.frame = TabBarLayout.splitButtonFrame(
                in: bounds.size,
                tabFrames: computed.tabFrames,
                scrolls: computed.scrolls,
                position: state.position
            )
            splitButton.accentColor = accentColor
            let splitHighlighted = state.split?.isActive == true || state.splitPicker != nil
            splitButton.isSplitActive = splitHighlighted
            splitButton.toolTip = splitHighlighted ? "Exit Split View" : "Split View Side by Side"
        }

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
            tab.canSplit = canSplit
            tab.isVertical = isVertical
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

        layoutSplitGroupBackdrop(frames: computed.tabFrames, split: state.split)

        if computed.scrolls, let activeFrame, currentActiveID != lastScrolledActiveID {
            documentView.scrollToVisible(activeFrame.insetBy(dx: isVertical ? 0 : -20, dy: isVertical ? -20 : 0))
        }
        lastScrolledActiveID = currentActiveID
        updateOverflowFade()
    }

    @objc private func scrollClipViewBoundsDidChange(_ notification: Notification) {
        updateOverflowFade()
    }

    private func updateOverflowFade() {
        let isVertical = position.isVertical
        let viewportSize = isVertical ? scrollContainer.bounds.height : scrollContainer.bounds.width
        guard viewportSize > 0 else {
            scrollContainer.layer?.mask = nil
            return
        }
        let edges = TabBarLayout.overflowEdges(
            scrollOffset: isVertical ? scrollView.contentView.bounds.origin.y : scrollView.contentView.bounds.origin.x,
            contentWidth: isVertical ? documentView.bounds.height : documentView.bounds.width,
            viewportWidth: viewportSize
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !edges.leading && !edges.trailing {
            scrollContainer.layer?.mask = nil
        } else {
            let fadeSize = min(22, viewportSize * 0.2)
            let startFrac = edges.leading ? Double(fadeSize / viewportSize) : 0
            let endFrac = edges.trailing ? Double(1 - fadeSize / viewportSize) : 1
            overflowFadeMask.startPoint = isVertical ? CGPoint(x: 0.5, y: 1.0) : CGPoint(x: 0, y: 0.5)
            overflowFadeMask.endPoint = isVertical ? CGPoint(x: 0.5, y: 0.0) : CGPoint(x: 1, y: 0.5)
            overflowFadeMask.frame = scrollContainer.bounds
            overflowFadeMask.colors = [
                (edges.leading ? NSColor.clear : NSColor.black).cgColor,
                NSColor.black.cgColor,
                NSColor.black.cgColor,
                (edges.trailing ? NSColor.clear : NSColor.black).cgColor,
            ]
            overflowFadeMask.locations = [
                0,
                NSNumber(value: startFrac),
                NSNumber(value: endFrac),
                1,
            ]
            if scrollContainer.layer?.mask !== overflowFadeMask {
                scrollContainer.layer?.mask = overflowFadeMask
            }
        }
        CATransaction.commit()
    }

    private func layoutSplitGroupBackdrop(frames: [TabItemFrame], split: TabBarSplitState?) {
        guard let split,
              let leftFrame = frames.first(where: { $0.id == split.leftID })?.frame,
              let rightFrame = frames.first(where: { $0.id == split.rightID })?.frame else {
            splitGroupBackdrop.isHidden = true
            return
        }
        let union = leftFrame.union(rightFrame)
        splitGroupBackdrop.frame = union
        if position.isVertical {
            splitGroupBackdrop.layer?.cornerRadius = 13
            let midY = (((leftFrame.maxY + rightFrame.minY) / 2) - union.minY).rounded()
            let dividerW: CGFloat = max(16, union.width - 20)
            splitGroupDivider.frame = CGRect(
                x: ((union.width - dividerW) / 2).rounded(),
                y: midY,
                width: dividerW,
                height: 1
            )
        } else {
            splitGroupBackdrop.layer?.cornerRadius = union.height / 2
            let midX = (((leftFrame.maxX + rightFrame.minX) / 2) - union.minX).rounded()
            let dividerH: CGFloat = max(10, union.height - 14)
            splitGroupDivider.frame = CGRect(
                x: midX,
                y: ((union.height - dividerH) / 2).rounded(),
                width: 1,
                height: dividerH
            )
        }
        splitGroupBackdrop.isHidden = false
        updateSplitGroupBackdropAppearance()
    }

    private func updateSplitGroupBackdropAppearance() {
        guard let split = currentSplit else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if split.isActive {
                splitGroupBackdrop.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.10)
                    : NSColor.white.withAlphaComponent(0.46)).cgColor
                splitGroupBackdrop.layer?.borderWidth = 0.5
                splitGroupBackdrop.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.18)
                    : NSColor.black.withAlphaComponent(0.08)).cgColor
                splitGroupBackdrop.layer?.shadowColor = NSColor.black.cgColor
                splitGroupBackdrop.layer?.shadowOpacity = isDark ? 0.22 : 0.08
                splitGroupBackdrop.layer?.shadowRadius = 4
                splitGroupBackdrop.layer?.shadowOffset = CGSize(width: 0, height: -1)
                splitGroupDivider.isHidden = true
            } else {
                splitGroupBackdrop.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.055)
                    : NSColor.black.withAlphaComponent(0.045)).cgColor
                splitGroupBackdrop.layer?.borderWidth = 0.5
                splitGroupBackdrop.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.11)
                    : NSColor.black.withAlphaComponent(0.07)).cgColor
                splitGroupBackdrop.layer?.shadowOpacity = 0
                splitGroupDivider.isHidden = false
                splitGroupDivider.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.10)).cgColor
            }
        }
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
        tab.onOptionClick = { [weak self] id in self?.onSplitWindow?(id, .right) }
        tab.onClose = { [weak self] id in self?.onClose?(id) }
        tab.onTogglePin = { [weak self] id in self?.onTogglePin?(id) }
        tab.onBeginSplitPicker = { [weak self] id in self?.onBeginSplitPicker?(id) }
        tab.onUnsplit = { [weak self] in self?.onUnsplit?() }
        tab.onSwapSplit = { [weak self] in self?.onSwapSplit?() }
        tab.onResetSplit = { [weak self] in self?.onResetSplit?() }
        tab.onContextMenuWillOpen = { [weak self] in self?.onContextMenuWillOpen?() }
        tab.onContextMenuDidClose = { [weak self] in self?.onContextMenuDidClose?() }
        tab.onHoverEnter = { [weak self, weak tab] id in
            guard let self, self.drag == nil, let tab, let anchor = self.anchorRectAX(for: tab) else { return }
            self.onHoverEnter?(id, anchor)
        }
        tab.onHoverExit = { [weak self] id in
            guard let self, self.drag == nil else { return }
            self.onHoverExit?(id)
        }
        tab.onDragBegan = { [weak self] id, grabOffset in
            self?.handleDragBegan(windowID: id, grabOffset: grabOffset) ?? false
        }
        tab.onDragMoved = { [weak self] id, pointerDocPos in
            self?.handleDragMoved(windowID: id, pointerDocPos: pointerDocPos)
        }
        tab.onDragEnded = { [weak self] id in
            self?.handleDragEnded(windowID: id)
        }
        documentView.addSubview(tab)
        tabs[windowID] = tab
        return tab
    }

    private func handleDragBegan(windowID: UInt32, grabOffset: CGFloat) -> Bool {
        guard currentFrames.count > 1,
              let originalIndex = currentFrames.firstIndex(where: { $0.id == windowID }),
              let tab = tabs[windowID] else { return false }
        drag = DragState(
            windowID: windowID,
            originalIndex: originalIndex,
            restingFrames: currentFrames,
            grabOffset: grabOffset,
            targetIndex: originalIndex
        )
        if let split = currentSplit, split.leftID == windowID || split.rightID == windowID {
            splitGroupBackdrop.isHidden = true
        }
        documentView.addSubview(tab, positioned: .above, relativeTo: nil)
        if !cursorPushed { NSCursor.closedHand.push(); cursorPushed = true }
        onDragBegan?()
        return true
    }

    private func handleDragMoved(windowID: UInt32, pointerDocPos: CGFloat) {
        guard var d = drag, d.windowID == windowID, let tab = tabs[windowID] else { return }
        let isVertical = position.isVertical
        if isVertical {
            let minY = TabBarLayout.topInset - 4
            let maxY = max(minY, documentView.bounds.height - TabBarLayout.bottomInset - tab.frame.height + 4)
            tab.frame.origin.y = min(max(pointerDocPos - d.grabOffset, minY), maxY)
            if documentView.bounds.height > scrollView.bounds.height {
                documentView.scrollToVisible(tab.frame.insetBy(dx: 0, dy: -24))
            }
        } else {
            let minX = TabBarLayout.horizontalInset - 4
            let maxX = max(minX, documentView.bounds.width - TabBarLayout.horizontalInset - tab.frame.width + 4)
            tab.frame.origin.x = min(max(pointerDocPos - d.grabOffset, minX), maxX)
            if documentView.bounds.width > scrollView.bounds.width {
                documentView.scrollToVisible(tab.frame.insetBy(dx: -24, dy: 0))
            }
        }

        let activeSplitPair = currentSplit.map { SplitPair(leftID: $0.leftID, rightID: $0.rightID, ratio: $0.ratio) }
        guard let newTarget = TabBarLayout.dropIndex(forMid: isVertical ? tab.frame.midY : tab.frame.midX,
                                                     isVertical: isVertical,
                                                     restingFrames: d.restingFrames,
                                                     draggingID: windowID,
                                                     split: activeSplitPair,
                                                     pinnedIDs: currentPinnedIDs),
              newTarget != d.targetIndex else { return }
        d.targetIndex = newTarget
        drag = d
        let reordered = TabBarLayout.reorderedFrames(from: d.restingFrames, draggingID: windowID,
                                                     targetIndex: newTarget, isVertical: isVertical)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for item in reordered where item.id != windowID {
                tabs[item.id]?.animator().frame = item.frame
            }
            if let split = currentSplit,
               split.leftID != windowID, split.rightID != windowID,
               let lf = reordered.first(where: { $0.id == split.leftID })?.frame,
               let rf = reordered.first(where: { $0.id == split.rightID })?.frame {
                splitGroupBackdrop.animator().frame = lf.union(rf)
            }
        }
    }

    private func handleDragEnded(windowID: UInt32) {
        guard let d = drag, d.windowID == windowID else { return }
        drag = nil
        if cursorPushed { NSCursor.pop(); cursorPushed = false }

        let reordered = TabBarLayout.reorderedFrames(from: d.restingFrames, draggingID: windowID,
                                                     targetIndex: d.targetIndex, isVertical: position.isVertical)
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
            layoutSplitGroupBackdrop(frames: reordered, split: currentSplit)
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
    var onDoubleClick: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        onBackgroundMouseDown?()
    }
}

private final class DesktabBarRootView: NSView {
    var onMouseExited: (() -> Void)?
    var onBackgroundMouseDown: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        onBackgroundMouseDown?()
    }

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
private final class DesktabTabView: NSView, NSMenuDelegate {
    let windowID: UInt32
    var onClick: ((UInt32) -> Void)?
    var onOptionClick: ((UInt32) -> Void)?
    var onClose: ((UInt32) -> Void)?
    var onTogglePin: ((UInt32) -> Void)?
    var onBeginSplitPicker: ((UInt32) -> Void)?
    var onUnsplit: (() -> Void)?
    var onSwapSplit: (() -> Void)?
    var onResetSplit: (() -> Void)?
    var onContextMenuWillOpen: (() -> Void)?
    var onContextMenuDidClose: (() -> Void)?
    var onHoverEnter: ((UInt32) -> Void)?
    var onHoverExit: ((UInt32) -> Void)?
    var onDragBegan: ((UInt32, CGFloat) -> Bool)?
    var onDragMoved: ((UInt32, CGFloat) -> Void)?
    var onDragEnded: ((UInt32) -> Void)?

    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    var isBarKey: Bool = false { didSet { if isBarKey != oldValue { updateAppearance() } } }
    var canSplit: Bool = false
    var isVertical: Bool = false { didSet { if isVertical != oldValue { needsLayout = true } } }

    private static let dragThreshold: CGFloat = 5
    private static let closeSize: CGFloat = 18

    private let cardView = NSView()
    private let iconView = NSImageView()
    private let badgeDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let titleFadeMask = CAGradientLayer()
    private let pinIconView = NSImageView()
    private let closePill = NSView()
    private let closeIconView = NSImageView()

    private var hasBadge = false
    private var isActiveTab = false
    private var isPinnedTab = false
    private var splitPane: SplitPane?
    private var isSplitActive = false
    private var isHovered = false
    private var isCloseHovered = false
    private var isPressed = false
    private var isClosePressed = false
    private var isDraggingTab = false
    private var dragStartDocPos: CGFloat = 0
    private var dragStartTabMin: CGFloat = 0
    private var tracking: NSTrackingArea?

    init(windowID: UInt32) {
        self.windowID = windowID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 15
        cardView.layer?.masksToBounds = true
        addSubview(cardView)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        cardView.addSubview(iconView)

        badgeDot.wantsLayer = true
        badgeDot.layer?.masksToBounds = true
        badgeDot.isHidden = true
        cardView.addSubview(badgeDot)

        titleLabel.wantsLayer = true
        titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        cardView.addSubview(titleLabel)

        titleFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        titleFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        titleFadeMask.colors = [
            NSColor.black.cgColor,
            NSColor.black.cgColor,
            NSColor.clear.cgColor,
            NSColor.clear.cgColor,
        ]

        pinIconView.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        pinIconView.symbolConfiguration = .init(pointSize: 9, weight: .medium)
        pinIconView.contentTintColor = .secondaryLabelColor
        pinIconView.imageAlignment = .alignCenter
        pinIconView.isHidden = true
        cardView.addSubview(pinIconView)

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
        !isPinnedTab && !isDraggingTab && (isHovered || (isActiveTab && bounds.width >= 110))
    }

    private var isNestedInSplit: Bool {
        splitPane != nil && !isDraggingTab
    }

    private var cardRectInSelf: CGRect {
        isNestedInSplit ? bounds.insetBy(dx: 2, dy: 2) : bounds
    }

    private var closeEdgeInset: CGFloat {
        isNestedInSplit ? 4 : 6
    }

    private var closeRectInSelf: CGRect {
        let rect = cardRectInSelf
        let size = Self.closeSize
        return CGRect(x: rect.maxX - closeEdgeInset - size,
                      y: (rect.minY + (rect.height - size) / 2).rounded(),
                      width: size, height: size)
    }

    override func layout() {
        super.layout()
        let cardRect = cardRectInSelf
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardView.frame = cardRect
        cardView.layer?.cornerRadius = isVertical ? 11 : cardRect.height / 2

        let iconSize: CGFloat = 16
        if isPinnedTab && !isVertical {
            iconView.frame = CGRect(
                x: ((cardRect.width - iconSize) / 2).rounded(),
                y: ((cardRect.height - iconSize) / 2).rounded(),
                width: iconSize, height: iconSize
            )
            layoutBadge(in: cardRect)
            titleLabel.isHidden = true
            titleLabel.layer?.mask = nil
            pinIconView.isHidden = true
            closePill.isHidden = true
            CATransaction.commit()
            return
        }
        titleLabel.isHidden = false
        let leftPad: CGFloat = isNestedInSplit ? 9 : 12
        let rightPad: CGFloat = isNestedInSplit ? 9 : 12
        let gap: CGFloat = 7
        iconView.frame = CGRect(x: leftPad,
                                y: ((cardRect.height - iconSize) / 2).rounded(),
                                width: iconSize, height: iconSize)
        layoutBadge(in: cardRect)

        let closeVisible = shouldShowClose
        let showPinBadge = isPinnedTab && isVertical
        let closeSize = Self.closeSize
        let closeX = cardRect.width - closeEdgeInset - closeSize
        closePill.frame = CGRect(x: closeX,
                                 y: ((cardRect.height - closeSize) / 2).rounded(),
                                 width: closeSize, height: closeSize)
        closeIconView.frame = closePill.bounds
        closePill.isHidden = !closeVisible

        pinIconView.frame = closePill.frame
        pinIconView.isHidden = !showPinBadge

        let labelX = leftPad + iconSize + gap
        let labelWidth = max(12, cardRect.width - labelX - rightPad)
        let labelHeight: CGFloat = 15
        titleLabel.frame = CGRect(x: labelX,
                                  y: ((cardRect.height - labelHeight) / 2).rounded() + 0.5,
                                  width: labelWidth, height: labelHeight)

        if closeVisible || showPinBadge {
            let fadeEnd = max(0, min(labelWidth, closeX - labelX - 2))
            let fadeStart = max(0, fadeEnd - 14)
            let startFrac = labelWidth > 0 ? Double(fadeStart / labelWidth) : 0
            let endFrac = labelWidth > 0 ? Double(fadeEnd / labelWidth) : 0
            titleFadeMask.frame = titleLabel.bounds
            titleFadeMask.locations = [
                0,
                NSNumber(value: startFrac),
                NSNumber(value: endFrac),
                1,
            ]
            if titleLabel.layer?.mask !== titleFadeMask {
                titleLabel.layer?.mask = titleFadeMask
            }
        } else {
            titleLabel.layer?.mask = nil
        }
        CATransaction.commit()
    }

    private func layoutBadge(in cardRect: CGRect) {
        guard hasBadge else {
            badgeDot.isHidden = true
            return
        }
        badgeDot.isHidden = false
        // cardView is non-flipped (y = 0 at bottom, y = cardRect.height at top),
        // so iconView.frame.maxY is the top edge of the app icon.
        let size: CGFloat = 7
        let x = min(cardRect.width - size - 2, (iconView.frame.maxX - size * 0.55).rounded())
        let y = min(cardRect.height - size - 1, (iconView.frame.maxY - size * 0.65).rounded())
        badgeDot.frame = CGRect(x: x, y: y, width: size, height: size)
        badgeDot.layer?.cornerRadius = size / 2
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
        isPinnedTab = item.isPinned
        splitPane = item.splitPane
        isSplitActive = item.isSplitActive
        hasBadge = item.hasBadge
        badgeDot.isHidden = !hasBadge
        iconView.image = item.appIcon
        titleLabel.stringValue = item.tabLabel
        setAccessibilityLabel(item.title.isEmpty ? item.tabLabel : "\(item.tabLabel) — \(item.title)")
        updateAppearance()
        if !bounds.isEmpty {
            layoutBadge(in: cardRectInSelf)
        }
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
                titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
                iconView.alphaValue = 1.0
                titleLabel.alphaValue = 1.0
            } else if isActiveTab {
                let inSplit = splitPane != nil
                cardView.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.14 : (inSplit ? 0.19 : 0.21))
                    : NSColor.white.withAlphaComponent(isPressed ? 0.72 : (inSplit ? 0.88 : 0.84))).cgColor
                cardView.layer?.borderWidth = isBarKey ? 1.5 : 0.5
                cardView.layer?.borderColor = isBarKey
                    ? accentColor.withAlphaComponent(0.9).cgColor
                    : (isDark ? NSColor.white.withAlphaComponent(0.24) : NSColor.black.withAlphaComponent(0.08)).cgColor
                layer?.shadowColor = NSColor.black.cgColor
                layer?.shadowOpacity = isDark ? (inSplit ? 0.22 : 0.28) : 0.10
                layer?.shadowRadius = isDark ? (inSplit ? 3 : 4) : 3
                layer?.shadowOffset = CGSize(width: 0, height: -1)
                titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
                iconView.alphaValue = 1.0
                titleLabel.alphaValue = 1.0
            } else if isSplitActive {
                cardView.layer?.backgroundColor = isHovered
                    ? (isDark
                        ? NSColor.white.withAlphaComponent(isPressed ? 0.12 : 0.08)
                        : NSColor.white.withAlphaComponent(isPressed ? 0.34 : 0.42)).cgColor
                    : NSColor.clear.cgColor
                cardView.layer?.borderWidth = 0
                layer?.shadowOpacity = 0
                titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
                iconView.alphaValue = isHovered ? 0.98 : 0.90
                titleLabel.alphaValue = isHovered ? 0.96 : 0.88
            } else if isHovered {
                cardView.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.13 : 0.10)
                    : NSColor.white.withAlphaComponent(isPressed ? 0.36 : 0.48)).cgColor
                cardView.layer?.borderWidth = splitPane != nil ? 0 : 0.5
                cardView.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.12)
                    : NSColor.black.withAlphaComponent(0.06)).cgColor
                layer?.shadowOpacity = 0
                titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
                iconView.alphaValue = 0.96
                titleLabel.alphaValue = 0.94
            } else {
                if splitPane != nil {
                    cardView.layer?.backgroundColor = NSColor.clear.cgColor
                    cardView.layer?.borderWidth = 0
                } else {
                    cardView.layer?.backgroundColor = (isDark
                        ? NSColor.white.withAlphaComponent(0.055)
                        : NSColor.white.withAlphaComponent(0.28)).cgColor
                    cardView.layer?.borderWidth = 0.5
                    cardView.layer?.borderColor = (isDark
                        ? NSColor.white.withAlphaComponent(0.09)
                        : NSColor.black.withAlphaComponent(0.06)).cgColor
                }
                layer?.shadowOpacity = 0
                titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
                iconView.alphaValue = 0.88
                titleLabel.alphaValue = 0.86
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

            badgeDot.layer?.backgroundColor = NSColor.systemRed.cgColor
            badgeDot.layer?.borderWidth = 1
            badgeDot.layer?.borderColor = (isDark
                ? NSColor(calibratedWhite: 0.14, alpha: 0.92)
                : NSColor.white.withAlphaComponent(0.95)).cgColor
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
            let loc = superview.convert(event.locationInWindow, from: nil)
            dragStartDocPos = isVertical ? loc.y : loc.x
            dragStartTabMin = isVertical ? frame.minY : frame.minX
        }
        updateAppearance()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isClosePressed, isPressed, let superview else { return }
        let loc = superview.convert(event.locationInWindow, from: nil)
        let docPos = isVertical ? loc.y : loc.x
        if !isDraggingTab {
            guard abs(docPos - dragStartDocPos) >= Self.dragThreshold else { return }
            let grabOffset = dragStartDocPos - dragStartTabMin
            guard onDragBegan?(windowID, grabOffset) == true else { return }
            isDraggingTab = true
            isCloseHovered = false
            updateAppearance()
            needsLayout = true
        }
        onDragMoved?(windowID, docPos)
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
            if event.modifierFlags.contains(.option), canSplit {
                onOptionClick?(windowID)
            } else {
                onClick?(windowID)
            }
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, !isPinnedTab,
           bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClose?(windowID)
            return
        }
        super.otherMouseUp(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenuWillOpen?()
        let menu = NSMenu()
        menu.delegate = self

        let pinItem = NSMenuItem(title: isPinnedTab ? "Unpin Tab" : "Pin Tab", action: #selector(menuTogglePin), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)
        menu.addItem(.separator())

        if splitPane != nil {
            let swapItem = NSMenuItem(title: "Swap Split Panes", action: #selector(menuSwapSplit), keyEquivalent: "")
            swapItem.target = self
            menu.addItem(swapItem)

            let resetItem = NSMenuItem(title: "Reset Split to 50 / 50", action: #selector(menuResetSplit), keyEquivalent: "")
            resetItem.target = self
            menu.addItem(resetItem)

            let unsplitItem = NSMenuItem(title: "Unsplit View", action: #selector(menuUnsplit), keyEquivalent: "")
            unsplitItem.target = self
            menu.addItem(unsplitItem)
        } else if canSplit {
            let openSplit = NSMenuItem(title: "Open in Split View", action: #selector(menuOpenSplitView), keyEquivalent: "")
            openSplit.target = self
            menu.addItem(openSplit)
        }
        if let last = menu.items.last, !last.isSeparatorItem {
            menu.addItem(.separator())
        }
        let closeItem = NSMenuItem(title: "Close Window", action: #selector(menuClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    func menuDidClose(_ menu: NSMenu) {
        onContextMenuDidClose?()
    }

    @objc private func menuTogglePin() { onTogglePin?(windowID) }
    @objc private func menuOpenSplitView() { onBeginSplitPicker?(windowID) }
    @objc private func menuSwapSplit() { onSwapSplit?() }
    @objc private func menuResetSplit() { onResetSplit?() }
    @objc private func menuUnsplit() { onUnsplit?() }
    @objc private func menuClose() { onClose?(windowID) }
}

// MARK: - New-tab plus button in tab bar

@MainActor
private final class DesktabNewTabButton: NSView {
    var onClick: (() -> Void)?
    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    var isPickerOpen: Bool = false { didSet { if isPickerOpen != oldValue { updateAppearance() } } }

    private let iconView = NSImageView()
    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = frameRect.height > 0 ? frameRect.height / 2 : 14
        layer?.masksToBounds = true

        iconView.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Open App in New Tab")
        iconView.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        iconView.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isPickerOpen {
                layer?.backgroundColor = accentColor.withAlphaComponent(isPressed ? 0.34 : isHovered ? 0.28 : 0.22).cgColor
                layer?.borderWidth = 0.75
                layer?.borderColor = accentColor.withAlphaComponent(0.6).cgColor
                iconView.contentTintColor = accentColor
            } else if isHovered {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.18 : 0.12)
                    : NSColor.black.withAlphaComponent(isPressed ? 0.12 : 0.07)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.08)).cgColor
                iconView.contentTintColor = .labelColor
            } else {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.055)
                    : NSColor.white.withAlphaComponent(0.32)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.09)).cgColor
                iconView.contentTintColor = .secondaryLabelColor
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        let p = convert(event.locationInWindow, from: nil)
        if wasPressed && bounds.contains(p) {
            onClick?()
        }
    }
}

// MARK: - Split toggle button in tab bar

@MainActor
private final class DesktabSplitButton: NSView {
    var onClick: (() -> Void)?
    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    var isSplitActive: Bool = false { didSet { if isSplitActive != oldValue { updateAppearance() } } }

    private let iconView = NSImageView()
    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = frameRect.height > 0 ? frameRect.height / 2 : 14
        layer?.masksToBounds = true

        iconView.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Toggle Split View")
        iconView.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        iconView.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSplitActive {
                layer?.backgroundColor = accentColor.withAlphaComponent(isPressed ? 0.34 : isHovered ? 0.28 : 0.22).cgColor
                layer?.borderWidth = 0.75
                layer?.borderColor = accentColor.withAlphaComponent(0.6).cgColor
                iconView.contentTintColor = accentColor
            } else if isHovered {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.18 : 0.12)
                    : NSColor.black.withAlphaComponent(isPressed ? 0.12 : 0.07)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.08)).cgColor
                iconView.contentTintColor = .labelColor
            } else {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.055)
                    : NSColor.white.withAlphaComponent(0.32)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.09)).cgColor
                iconView.contentTintColor = .secondaryLabelColor
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        let p = convert(event.locationInWindow, from: nil)
        if wasPressed && bounds.contains(p) {
            onClick?()
        }
    }
}

// MARK: - Interactive split-view resize divider

@MainActor
private final class DesktabSplitDividerPanel: NSPanel {
    let displayID: UInt32
    var onResize: ((CGFloat, Bool) -> Void)?
    var onReset: (() -> Void)?
    var onSwap: (() -> Void)?
    var onUnsplit: (() -> Void)?

    var accentColor: NSColor = .systemBlue {
        didSet { dividerView.accentColor = accentColor }
    }

    private static let hitWidth: CGFloat = 14
    private let dividerView = DesktabSplitDividerView()
    private var contentFrameAX: CGRect = .zero
    private var primaryHeight: CGFloat = 0

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init(contentRect: CGRect(x: 0, y: 0, width: Self.hitWidth, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false

        dividerView.onDragMoved = { [weak self] screenX in
            self?.handleDrag(screenX: screenX, finished: false)
        }
        dividerView.onDragEnded = { [weak self] screenX in
            self?.handleDrag(screenX: screenX, finished: true)
        }
        dividerView.onDoubleClick = { [weak self] in self?.onReset?() }
        dividerView.onReset = { [weak self] in self?.onReset?() }
        dividerView.onSwap = { [weak self] in self?.onSwap?() }
        dividerView.onUnsplit = { [weak self] in self?.onUnsplit?() }
        contentView = dividerView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func apply(dividerFrameAX: CGRect, contentFrameAX: CGRect, primaryHeight: CGFloat) {
        self.contentFrameAX = contentFrameAX
        self.primaryHeight = primaryHeight
        guard !dividerView.isDragging else { return }
        let hitAX = CGRect(
            x: (dividerFrameAX.midX - Self.hitWidth / 2).rounded(),
            y: dividerFrameAX.minY,
            width: Self.hitWidth,
            height: dividerFrameAX.height
        )
        let targetCocoa = cocoaRect(fromAX: hitAX, primaryHeight: primaryHeight)
        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        dividerView.frame = CGRect(origin: .zero, size: targetCocoa.size)
    }

    private func handleDrag(screenX: CGFloat, finished: Bool) {
        guard contentFrameAX.width > 0 else { return }
        let ratio = TabBarLayout.splitRatio(forDividerMidX: screenX, in: contentFrameAX)
        let geom = TabBarLayout.splitPanes(in: contentFrameAX, ratio: ratio)
        let hitAX = CGRect(
            x: (geom.dividerFrame.midX - Self.hitWidth / 2).rounded(),
            y: geom.dividerFrame.minY,
            width: Self.hitWidth,
            height: geom.dividerFrame.height
        )
        let targetCocoa = cocoaRect(fromAX: hitAX, primaryHeight: primaryHeight)
        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        onResize?(ratio, finished)
    }
}

@MainActor
private final class DesktabSplitDividerView: NSView {
    var onDragMoved: ((CGFloat) -> Void)?
    var onDragEnded: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onReset: (() -> Void)?
    var onSwap: (() -> Void)?
    var onUnsplit: (() -> Void)?

    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    private(set) var isDragging = false

    private let pill = NSView()
    private var isHovered = false
    private var tracking: NSTrackingArea?
    private var cursorPushed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        pill.wantsLayer = true
        addSubview(pill)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func layout() {
        super.layout()
        layoutPill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func layoutPill() {
        let w: CGFloat = (isDragging || isHovered) ? 4 : 3
        let h: CGFloat = isDragging ? 60 : isHovered ? 52 : 40
        let clampedH = min(h, max(16, bounds.height - 24))
        pill.frame = CGRect(
            x: ((bounds.width - w) / 2).rounded(),
            y: ((bounds.height - clampedH) / 2).rounded(),
            width: w,
            height: clampedH
        )
        pill.layer?.cornerRadius = w / 2
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.10)
            layoutPill()
            if isDragging {
                pill.layer?.backgroundColor = accentColor.withAlphaComponent(0.95).cgColor
            } else if isHovered {
                pill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.60)
                    : NSColor.black.withAlphaComponent(0.40)).cgColor
            } else {
                pill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.24)
                    : NSColor.black.withAlphaComponent(0.18)).cgColor
            }
            CATransaction.commit()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        isDragging = true
        if !cursorPushed { NSCursor.resizeLeftRight.push(); cursorPushed = true }
        updateAppearance()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        onDragMoved?(NSEvent.mouseLocation.x)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
        updateAppearance()
        onDragEnded?(NSEvent.mouseLocation.x)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let reset = NSMenuItem(title: "Reset Split to 50 / 50", action: #selector(menuReset), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        let swap = NSMenuItem(title: "Swap Split Panes", action: #selector(menuSwap), keyEquivalent: "")
        swap.target = self
        menu.addItem(swap)

        menu.addItem(.separator())

        let unsplit = NSMenuItem(title: "Unsplit View", action: #selector(menuUnsplit), keyEquivalent: "")
        unsplit.target = self
        menu.addItem(unsplit)
        return menu
    }

    @objc private func menuReset() { onReset?() }
    @objc private func menuSwap() { onSwap?() }
    @objc private func menuUnsplit() { onUnsplit?() }
}

// MARK: - Split-view window picker shown in the open right pane

@MainActor
private final class DesktabSplitPickerPanel: NSPanel {
    let displayID: UInt32
    var onSelectCandidate: ((UInt32) -> Void)?
    var onOpenAppForSplit: (() -> Void)?
    var onCancel: (() -> Void)?

    var accentColor: NSColor = .systemBlue {
        didSet { pickerView.accentColor = accentColor }
    }

    private let pickerView = DesktabSplitPickerView()

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600),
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

        pickerView.onSelect = { [weak self] windowID in self?.onSelectCandidate?(windowID) }
        pickerView.onOpenApp = { [weak self] in self?.onOpenAppForSplit?() }
        pickerView.onCancel = { [weak self] in self?.onCancel?() }
        contentView = pickerView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func apply(state: TabBarSplitPickerState, primaryHeight: CGFloat) {
        let targetCocoa = cocoaRect(fromAX: state.pickerFrame, primaryHeight: primaryHeight)
        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        pickerView.frame = CGRect(origin: .zero, size: targetCocoa.size)
        pickerView.configure(candidates: state.candidates)
    }

    override func keyDown(with event: NSEvent) {
        switch Int64(event.keyCode) {
        case Hotkeys.escapeKey:
            onCancel?()
        case Hotkeys.up:
            pickerView.moveSelection(by: -1)
        case Hotkeys.down:
            pickerView.moveSelection(by: 1)
        case Hotkeys.returnKey, Hotkeys.enterKey:
            pickerView.activateSelected()
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
private final class DesktabSplitPickerView: NSView {
    var onSelect: ((UInt32) -> Void)?
    var onOpenApp: (() -> Void)?
    var onCancel: (() -> Void)?
    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }

    private static let rowHeight: CGFloat = 56
    private static let cardPadding: CGFloat = 8
    private static let maxCardWidth: CGFloat = 380

    private let backdropView = NSVisualEffectView()
    private let borderOverlay = NSView()
    private let closeButton = DesktabPickerCloseButton()
    private let cardView = NSView()
    private let scrollView = NSScrollView()
    private let documentView = DesktabFlippedDocumentView()
    private var rows: [DesktabSplitPickerRowView] = []
    private var candidates: [TabBarItemState] = []
    private var selectedIndex: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        backdropView.material = .underWindowBackground
        backdropView.blendingMode = .behindWindow
        backdropView.state = .active
        backdropView.autoresizingMask = [.width, .height]
        addSubview(backdropView)

        borderOverlay.wantsLayer = true
        borderOverlay.layer?.cornerRadius = 12
        borderOverlay.layer?.masksToBounds = true
        addSubview(borderOverlay)

        closeButton.onClick = { [weak self] in self?.onCancel?() }
        closeButton.toolTip = "Cancel Split View"
        addSubview(closeButton)

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 14
        cardView.layer?.masksToBounds = false
        addSubview(cardView)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = documentView
        cardView.addSubview(scrollView)

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    func configure(candidates: [TabBarItemState]) {
        self.candidates = candidates
        let totalRows = candidates.count + 1
        if selectedIndex >= totalRows {
            selectedIndex = max(0, totalRows - 1)
        }
        for row in rows { row.removeFromSuperview() }
        rows.removeAll()

        for (index, item) in candidates.enumerated() {
            let row = DesktabSplitPickerRowView(item: item)
            row.isHighlightedRow = index == selectedIndex
            row.onHover = { [weak self] in
                self?.setSelectedIndex(index)
            }
            row.onClick = { [weak self] in
                self?.onSelect?(item.id)
            }
            documentView.addSubview(row)
            rows.append(row)
        }

        let openAppIndex = candidates.count
        let openAppRow = DesktabSplitPickerRowView(
            symbolName: "plus",
            title: "Open Another App…",
            subtitle: "Launch an app in this split pane"
        )
        openAppRow.isHighlightedRow = openAppIndex == selectedIndex
        openAppRow.onHover = { [weak self] in
            self?.setSelectedIndex(openAppIndex)
        }
        openAppRow.onClick = { [weak self] in
            self?.onOpenApp?()
        }
        documentView.addSubview(openAppRow)
        rows.append(openAppRow)

        needsLayout = true
        updateAppearance()
    }

    func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        let next = (selectedIndex + delta + rows.count) % rows.count
        setSelectedIndex(next)
    }

    func activateSelected() {
        if candidates.indices.contains(selectedIndex) {
            onSelect?(candidates[selectedIndex].id)
        } else if selectedIndex == candidates.count {
            onOpenApp?()
        }
    }

    private func setSelectedIndex(_ index: Int) {
        guard index != selectedIndex, rows.indices.contains(index) else { return }
        selectedIndex = index
        for (i, row) in rows.enumerated() {
            row.isHighlightedRow = i == selectedIndex
        }
        documentView.scrollToVisible(rows[index].frame.insetBy(dx: 0, dy: -8))
    }

    override func layout() {
        super.layout()
        backdropView.frame = bounds
        borderOverlay.frame = bounds

        let closeSize: CGFloat = 24
        closeButton.frame = CGRect(x: bounds.width - 14 - closeSize, y: 14, width: closeSize, height: closeSize)

        let cardWidth = min(Self.maxCardWidth, max(220, bounds.width - 48))
        let contentHeight = CGFloat(rows.count) * Self.rowHeight
        let maxCardHeight = max(Self.rowHeight + 2 * Self.cardPadding, bounds.height - 120)
        let cardHeight = min(maxCardHeight, contentHeight + 2 * Self.cardPadding)
        let cardX = ((bounds.width - cardWidth) / 2).rounded()
        let idealTopY = max(56, (bounds.height * 0.16).rounded())
        let centeredY = ((bounds.height - cardHeight) / 2).rounded()
        let cardY = min(idealTopY, max(52, centeredY))

        cardView.frame = CGRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight)
        let innerRect = CGRect(
            x: Self.cardPadding,
            y: Self.cardPadding,
            width: max(0, cardWidth - 2 * Self.cardPadding),
            height: max(0, cardHeight - 2 * Self.cardPadding)
        )
        scrollView.frame = innerRect
        documentView.frame = CGRect(x: 0, y: 0, width: innerRect.width, height: max(innerRect.height, contentHeight))

        for (i, row) in rows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(i) * Self.rowHeight, width: innerRect.width, height: Self.rowHeight)
        }
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            borderOverlay.layer?.backgroundColor = (isDark
                ? NSColor(calibratedWhite: 0.12, alpha: 0.84)
                : NSColor(calibratedWhite: 0.96, alpha: 0.88)).cgColor
            borderOverlay.layer?.borderWidth = 1
            borderOverlay.layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.10)).cgColor

            cardView.layer?.backgroundColor = (isDark
                ? NSColor(calibratedWhite: 0.08, alpha: 0.92)
                : NSColor.white.withAlphaComponent(0.95)).cgColor
            cardView.layer?.borderWidth = 1
            cardView.layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
            cardView.layer?.shadowColor = NSColor.black.cgColor
            cardView.layer?.shadowOpacity = isDark ? 0.42 : 0.14
            cardView.layer?.shadowRadius = 18
            cardView.layer?.shadowOffset = CGSize(width: 0, height: -6)
        }
    }
}

@MainActor
private final class DesktabPickerCloseButton: NSView {
    var onClick: (() -> Void)?
    private let iconView = NSImageView()
    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        iconView.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel Split View")
        iconView.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func layout() { super.layout(); iconView.frame = bounds }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isPressed {
                layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.20) : NSColor.black.withAlphaComponent(0.14)).cgColor
                iconView.contentTintColor = .labelColor
            } else if isHovered {
                layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.08)).cgColor
                iconView.contentTintColor = .labelColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                iconView.contentTintColor = .secondaryLabelColor
            }
        }
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; updateAppearance() }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; updateAppearance() }
    override func mouseDown(with event: NSEvent) { isPressed = true; updateAppearance() }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }
}

@MainActor
private final class DesktabSplitPickerRowView: NSView {
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    var isHighlightedRow: Bool = false { didSet { if isHighlightedRow != oldValue { updateAppearance() } } }

    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var isPressed = false
    private var tracking: NSTrackingArea?

    init(item: TabBarItemState) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 8
        iconBadge.layer?.masksToBounds = true
        addSubview(iconBadge)

        iconView.image = item.appIcon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconBadge.addSubview(iconView)

        let primaryText = item.title.isEmpty ? item.tabLabel : item.title
        let secondaryText: String = {
            if !item.appName.isEmpty && item.appName != primaryText { return item.appName }
            if item.tabLabel != primaryText { return item.tabLabel }
            return ""
        }()

        titleLabel.stringValue = primaryText
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(titleLabel)

        subtitleLabel.stringValue = secondaryText
        subtitleLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(subtitleLabel)

        updateAppearance()
    }

    init(symbolName: String, title: String, subtitle: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 8
        iconBadge.layer?.masksToBounds = true
        addSubview(iconBadge)

        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
        iconView.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        iconView.contentTintColor = .labelColor
        iconView.imageAlignment = .alignCenter
        iconBadge.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(titleLabel)

        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(subtitleLabel)

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func layout() {
        super.layout()
        let badgeSize: CGFloat = 36
        let leftPad: CGFloat = 10
        iconBadge.frame = CGRect(
            x: leftPad,
            y: ((bounds.height - badgeSize) / 2).rounded(),
            width: badgeSize,
            height: badgeSize
        )
        let iconSize: CGFloat = 20
        iconView.frame = CGRect(
            x: ((badgeSize - iconSize) / 2).rounded(),
            y: ((badgeSize - iconSize) / 2).rounded(),
            width: iconSize,
            height: iconSize
        )

        let textX = leftPad + badgeSize + 12
        let textW = max(20, bounds.width - textX - 12)
        if subtitleLabel.stringValue.isEmpty {
            titleLabel.frame = CGRect(x: textX, y: ((bounds.height - 17) / 2).rounded(), width: textW, height: 17)
            subtitleLabel.isHidden = true
        } else {
            subtitleLabel.isHidden = false
            titleLabel.frame = CGRect(x: textX, y: 11, width: textW, height: 17)
            subtitleLabel.frame = CGRect(x: textX, y: 30, width: textW, height: 15)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isPressed {
                layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.11)).cgColor
            } else if isHighlightedRow {
                layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.06)).cgColor
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
            iconBadge.layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.05)).cgColor
        }
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?()
        }
    }
}

import AppKit
import DeskTabsCore
import QuartzCore

/// State for one window tab in the DeskTabs tab bar.
struct TabBarItemState {
    let id: UInt32
    let title: String
    let appName: String
    let tabLabel: String
    let appIcon: NSImage?
    let hasBadge: Bool
    let isActive: Bool
    let isPinned: Bool
    /// Its window is in macOS full screen, so it can't be split or moved.
    let isFullScreen: Bool
    let splitPane: SplitPane?
    let isSplitActive: Bool

    /// Window title, or the tab label for windows that don't report one.
    var displayTitle: String { title.isEmpty ? tabLabel : title }
}

/// Active or remembered side-by-side split state on one display.
struct TabBarSplitState: Equatable {
    let pair: SplitPair
    let dividerFrame: CGRect      // AX coordinates of the gap between left and right panes
    let isActive: Bool
}

/// Pending split-view picker shown in the right half while choosing the second window.
struct TabBarSplitPickerState {
    let leftID: UInt32
    let pickerFrame: CGRect       // AX coordinates of the open right pane
    let candidates: [TabBarItemState]
}

/// Snapshot of one display's DeskTabs group.
struct TabBarDisplayState {
    let display: Display
    /// The display is showing a full-screen window, so the bar floats over it and only shows at the screen edge.
    let isFullScreen: Bool
    /// The bar only shows at the screen edge: over a full-screen window, or beside windows that make room for it.
    let hidesBar: Bool
    /// The windows are making room for a bar that hides.
    let isRevealed: Bool
    let position: TabBarPosition
    let parentFrame: CGRect       // AX coordinates of the Liquid Glass parent window
    let barFrame: CGRect          // AX coordinates of the floating tab strip band inside parentFrame
    let contentFrame: CGRect      // AX coordinates of the padded window area inside parentFrame
    let items: [TabBarItemState]
    let split: TabBarSplitState?
    let splitPicker: TabBarSplitPickerState?
    let backdropAnchorWindowID: UInt32?
    let desktops: [TabBarDesktopState]
    let suggestedDesktopName: String
    /// Desktops on the other displays, which tabs can move to.
    let otherDisplays: [TabMoveDestinations]

    /// This display's desktops that aren't showing.
    var moveDestinationsHere: TabMoveDestinations {
        TabMoveDestinations(displayID: display.id, displayName: "", desktops: desktops.filter { !$0.isActive })
    }
}

/// Manages one Liquid Glass parent backdrop + floating pill tab bar + optional split divider/picker per display,
/// plus one shared hover preview card.
@MainActor
final class TabBarController {
    var onSelectWindow: ((UInt32, UInt32) -> Void)?
    var onCloseWindow: ((UInt32, UInt32) -> Void)?
    var onReorderWindow: ((UInt32, Int, UInt32) -> Void)?
    var onKeyAction: ((TabBarKeyAction, UInt32) -> Void)?
    /// Emitted when a tab bar gains or loses keyboard focus.
    var onBarKeyChanged: ((Bool, UInt32) -> Void)?
    var onSetBarPosition: ((TabBarPosition) -> Void)?
    var onToggleAutoHide: (() -> Void)?
    /// Whether the setting is on, for the bar's menu.
    var barAutoHides = false
    /// Starts the windows' share of a hiding bar coming into view or leaving on a desktop, given how much of it shows.
    var slideWindows: ((_ isShown: Bool, _ shown: CGFloat, _ displayID: UInt32) -> WindowSlide?)?
    var onSplitCommand: ((SplitCommand, UInt32) -> Void)?
    var onOpenApp: ((URL, AppLaunchMode, UInt32) -> Void)?
    var onTogglePin: ((UInt32, UInt32) -> Void)?
    var onDesktopCommand: ((DesktopCommand, UInt32) -> Void)?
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
    private var backdrops: [UInt32: DeskTabsBackdropPanel] = [:]
    private var panels: [UInt32: DeskTabsBarPanel] = [:]
    private var dividers: [UInt32: DeskTabsSplitDividerPanel] = [:]
    private var pickers: [UInt32: DeskTabsSplitPickerPanel] = [:]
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
    private let reveal = BarReveal()
    private var slides: [UInt32: BarSlide] = [:]

    init() {
        reveal.isHeld = { [weak self] displayID in
            guard let self else { return false }
            return self.isDragging || self.isContextMenuOpen || self.appPickerDisplayID == displayID
                || self.panels[displayID]?.isKeyWindow == true || self.dividers[displayID]?.isDragging == true
        }
        reveal.onChange = { [weak self] displayID, isShown in self?.setBarShown(isShown, onDisplay: displayID) }
        appPickerPanel.onSelectApp = { [weak self] app, mode in
            guard let self, let displayID = self.appPickerDisplayID else { return }
            self.appPickerDisplayID = nil
            self.panels[displayID]?.isAppPickerOpen = false
            self.onOpenApp?(app.url, mode, displayID)
        }
        appPickerPanel.onSelectTab = { [weak self] tab, isSplit in
            guard let self, let displayID = self.appPickerDisplayID else { return }
            self.appPickerDisplayID = nil
            self.panels[displayID]?.isAppPickerOpen = false
            // Panes share one display and desktop, so a window anywhere else can only be switched to.
            if isSplit, tab.displayID == displayID, tab.desktopName == nil {
                self.onSplitCommand?(.pair(windowID: tab.item.id, side: .right), displayID)
            } else {
                self.onSelectWindow?(tab.item.id, tab.displayID)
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
        for (id, state) in displays {
            guard let old = states[id], old.isFullScreen != state.isFullScreen || old.hidesBar != state.hidesBar else { continue }
            let panel = panels[id]
            if !old.isFullScreen, state.isRevealed, panel?.isVisible == true {
                reveal.adopt(id)
            } else if !old.isFullScreen, !state.isFullScreen, !state.hidesBar, let panel {
                // It stops hiding, wherever it was on its way.
                reveal.reset(id)
                stopSlide(id)
                panel.slide(to: 1)
                panel.alphaValue = 1
            } else {
                removeBar(id)
            }
        }
        states = displays
        reveal.watch(displays.compactMapValues {
            $0.hidesBar ? .init(display: $0.display.frame, position: $0.position, barFrame: $0.barFrame) : nil
        })
        let activeDisplayIDs = Set(displays.keys)
        let activeWindowIDs = Set(displays.values.flatMap { $0.items.map(\.id) })

        for id in Array(backdrops.keys) where !activeDisplayIDs.contains(id) {
            backdrops.removeValue(forKey: id)?.orderOut(nil)
        }
        for id in Array(panels.keys) where !activeDisplayIDs.contains(id) {
            stopSlide(id)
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
            if state.isFullScreen {
                updateFullScreenBar(state, displayID: displayID, primaryHeight: primaryHeight)
                continue
            }
            let backdrop = backdrops[displayID] ?? makeBackdrop(for: displayID)
            backdrop.apply(parentFrameAX: state.parentFrame, activeWindowID: anchorID, primaryHeight: primaryHeight)
            backdrop.showEmptyMessage(for: state.items.isEmpty ? state.desktops.first(where: \.isActive)?.name : nil,
                                      contentFrameAX: state.contentFrame, primaryHeight: primaryHeight)

            let panel = panels[displayID] ?? makePanel(for: displayID)
            panel.accentColor = accentColor
            panel.apply(state: state, primaryHeight: primaryHeight)
            if !state.hidesBar, !panel.isVisible { panel.orderFrontRegardless() }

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
                // During a slide it moves with the windows, whose end this already describes.
                picker.apply(state: pickerState, primaryHeight: primaryHeight,
                             keepsFrame: slides[displayID] != nil && picker.isVisible)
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
        for id in Array(slides.keys) { stopSlide(id) }
        states.removeAll()
        reveal.watch([:])
        previews.clear()
    }

    // MARK: - Bar that hides

    private func removeBar(_ displayID: UInt32) {
        reveal.reset(displayID)
        stopSlide(displayID)
        backdrops.removeValue(forKey: displayID)?.orderOut(nil)
        if let panel = panels.removeValue(forKey: displayID) {
            panel.cancelDragIfNeeded()
            panel.orderOut(nil)
        }
        if hovered?.displayID == displayID { dismissPreview(animated: false) }
    }

    /// Keeps the bar's contents current whether or not it is showing.
    private func updateFullScreenBar(_ state: TabBarDisplayState, displayID: UInt32, primaryHeight: CGFloat) {
        dividers.removeValue(forKey: displayID)?.orderOut(nil)
        pickers.removeValue(forKey: displayID)?.orderOut(nil)
        let backdrop = backdrops[displayID] ?? makeBackdrop(for: displayID)
        backdrop.floatsOverFullScreen = true
        backdrop.apply(parentFrameAX: state.barFrame, activeWindowID: nil, primaryHeight: primaryHeight)
        let panel = panels[displayID] ?? makePanel(for: displayID)
        panel.accentColor = accentColor
        panel.apply(state: state, primaryHeight: primaryHeight)
    }

    private func setBarShown(_ isShown: Bool, onDisplay displayID: UInt32) {
        if states[displayID]?.isFullScreen == false { slideBar(isShown, onDisplay: displayID); return }
        guard let state = states[displayID], state.isFullScreen, let backdrop = backdrops[displayID],
              let panel = panels[displayID], let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        let resting = cocoaRect(fromAX: state.barFrame, primaryHeight: primaryHeight)
        let slide: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 16
        let away = switch state.position {
        case .top: resting.offsetBy(dx: 0, dy: slide)
        case .bottom: resting.offsetBy(dx: 0, dy: -slide)
        case .left: resting.offsetBy(dx: -slide, dy: 0)
        case .right: resting.offsetBy(dx: slide, dy: 0)
        }
        let windows: [NSPanel] = [backdrop, panel]
        if isShown {
            for window in windows where !window.isVisible {
                window.alphaValue = 0
                window.setFrame(away, display: true)
            }
            for window in windows { window.orderFrontRegardless() }
        } else {
            dismissPreview(animated: false)
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = isShown ? 0.18 : 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: isShown ? .easeOut : .easeIn)
            for window in windows {
                window.animator().alphaValue = isShown ? 1 : 0
                window.animator().setFrame(isShown ? resting : away, display: true)
            }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // It may have been called back, or replaced, while it was leaving.
                guard !isShown, let self, !self.reveal.isShown(displayID) || self.panels[displayID] !== panel else { return }
                for window in windows { window.orderOut(nil) }
            }
        })
    }

    /// Slides a desktop's bar and windows as one: the bar stays against the window's edge the whole way.
    private func slideBar(_ isShown: Bool, onDisplay displayID: UInt32) {
        guard let state = states[displayID], state.hidesBar, let panel = panels[displayID] else { return }
        let start = slides[displayID]?.shown ?? (isShown ? 0 : 1)
        stopSlide(displayID)
        dismissPreview(animated: false)
        // It comes back in its new place once the panes have settled.
        dividers[displayID]?.orderOut(nil)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            fadeBar(isShown, panel: panel, onDisplay: displayID)
            return
        }
        panel.slide(to: start)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let windows = slideWindows?(isShown, start, displayID)
        let primaryHeight = NSScreen.screens.first?.frame.height
        slides[displayID] = BarSlide(from: start, showing: isShown, step: { [weak self] done, shown in
            windows?.move(done)
            panel.slide(to: shown)
            if let pickerFrame = windows?.pickerFrame, let primaryHeight {
                self?.pickers[displayID]?.place(at: pickerFrame(done), primaryHeight: primaryHeight)
            }
        }, completion: { [weak self] in
            guard let self else { return }
            self.slides[displayID] = nil
            windows?.finish()
            if !isShown {
                panel.orderOut(nil)
                panel.slide(to: 1)
            }
        })
    }

    /// For Reduce Motion: windows go straight to their new frames and the bar fades.
    private func fadeBar(_ isShown: Bool, panel: DeskTabsBarPanel, onDisplay displayID: UInt32) {
        if isShown {
            slideWindows?(true, 0, displayID)?.finish()
            if !panel.isVisible { panel.alphaValue = 0 }
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = isShown ? 0.18 : 0.12
            panel.animator().alphaValue = isShown ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard !isShown, let self, !self.reveal.isShown(displayID), self.panels[displayID] === panel else { return }
                panel.orderOut(nil)
                self.slideWindows?(false, 1, displayID)?.finish()
            }
        })
    }

    private func stopSlide(_ displayID: UInt32) {
        slides.removeValue(forKey: displayID)?.stop()
    }

    // MARK: - Panel creation

    private func makeBackdrop(for displayID: UInt32) -> DeskTabsBackdropPanel {
        let backdrop = DeskTabsBackdropPanel()
        backdrops[displayID] = backdrop
        return backdrop
    }

    private func makePanel(for displayID: UInt32) -> DeskTabsBarPanel {
        let panel = DeskTabsBarPanel(displayID: displayID)
        panel.accentColor = accentColor
        panel.onKeyChanged = { [weak self] isKey in self?.onBarKeyChanged?(isKey, displayID) }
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
        panel.onSplitCommand = { [weak self] command in
            guard let self else { return }
            self.dismissAppPicker()
            self.dismissPreview(animated: false)
            self.onSplitCommand?(command, displayID)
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
        panel.onDesktopCommand = { [weak self] command in
            guard let self else { return }
            self.dismissAppPicker()
            self.dismissPreview(animated: false)
            self.onDesktopCommand?(command, displayID)
        }
        panel.onSetBarPosition = { [weak self] in self?.onSetBarPosition?($0) }
        panel.onToggleAutoHide = { [weak self] in self?.onToggleAutoHide?() }
        panel.barAutoHides = { [weak self] in self?.barAutoHides ?? false }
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

    private func makePicker(for displayID: UInt32) -> DeskTabsSplitPickerPanel {
        let picker = DeskTabsSplitPickerPanel(displayID: displayID)
        picker.accentColor = accentColor
        picker.onSelectCandidate = { [weak self] windowID in
            self?.onSplitCommand?(.completePick(windowID: windowID), displayID)
        }
        picker.onOpenAppForSplit = { [weak self] in
            guard let self, let leftID = self.states[displayID]?.splitPicker?.leftID else { return }
            self.openSplitAppPicker(leftID: leftID, onDisplay: displayID)
        }
        picker.onCancel = { [weak self] in
            self?.onSplitCommand?(.cancelPick, displayID)
        }
        pickers[displayID] = picker
        return picker
    }

    private func makeDivider(for displayID: UInt32) -> DeskTabsSplitDividerPanel {
        let divider = DeskTabsSplitDividerPanel(displayID: displayID)
        divider.accentColor = accentColor
        divider.onCommand = { [weak self] command in
            guard let self else { return }
            self.dismissPreview(animated: false)
            self.onSplitCommand?(command, displayID)
        }
        dividers[displayID] = divider
        return divider
    }

    /// Gives the tab bar keyboard focus.
    func focusBar(onDisplay displayID: UInt32) {
        panels[displayID]?.activateBar()
    }

    // MARK: - New-tab app picker & quick switcher orchestration

    func openAppPicker(onDisplay displayID: UInt32) {
        reveal.show(displayID)
        guard let anchor = panels[displayID]?.newTabAnchorAX else { return }
        toggleAppPicker(onDisplay: displayID, anchorAX: anchor)
    }

    func openQuickSwitcher(onDisplay displayID: UInt32) {
        if appPickerDisplayID == displayID, appPickerPanel.isVisible {
            dismissAppPicker()
            return
        }
        let otherDisplays = states.keys.filter { $0 != displayID }.sorted()
        let tabs = ([displayID] + otherDisplays).flatMap { id -> [SwitcherTab] in
            let desktops = states[id]?.desktops ?? []
            return (desktops.filter(\.isActive) + desktops.filter { !$0.isActive }).flatMap { desktop in
                desktop.items.map {
                    SwitcherTab(item: $0, displayID: id, desktopName: desktop.isActive ? nil : desktop.name)
                }
            }
        }
        presentAppPicker(mode: .quickSwitcher(tabs: tabs), placement: .centered, onDisplay: displayID)
    }

    private func openSplitAppPicker(leftID: UInt32, onDisplay displayID: UInt32) {
        guard let state = states[displayID] else { return }
        presentAppPicker(mode: .splitLaunch(leftID: leftID),
                         placement: .overPane(state.splitPicker?.pickerFrame ?? state.contentFrame),
                         onDisplay: displayID)
    }

    private func presentAppPicker(mode: AppPickerMode, placement: AppPickerPlacement, onDisplay displayID: UInt32) {
        dismissAppPicker()
        dismissPreview(animated: false)
        guard let state = states[displayID],
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        appPickerDisplayID = displayID
        if case .newTab = mode { panels[displayID]?.isAppPickerOpen = true }
        appPickerPanel.accentColor = accentColor
        appPickerPanel.show(mode: mode, placement: placement, barPosition: state.position,
                            barFrameAX: state.barFrame, visibleFrameAX: state.display.visibleFrame,
                            primaryHeight: primaryHeight)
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
        presentAppPicker(mode: .newTab, placement: .besideBar(anchorAX), onDisplay: displayID)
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
private final class DeskTabsBackdropPanel: NSPanel {
    static let cornerRadius: CGFloat = 18

    private let surfaceView: NSView
    private var activeWindowID: UInt32?
    /// Backs only the tab bar, above a full-screen window, and is shown and hidden along with it.
    var floatsOverFullScreen = false {
        didSet { level = floatsOverFullScreen ? .floating : .normal }
    }
    private var reorderWork: DispatchWorkItem?
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyHint = NSTextField(labelWithString: "Press + to open an app")
    private let emptyStack = NSStackView()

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

        emptyTitle.font = .systemFont(ofSize: 17, weight: .semibold)
        emptyTitle.textColor = .labelColor
        emptyHint.font = .systemFont(ofSize: 13)
        emptyHint.textColor = .secondaryLabelColor
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 4
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(emptyHint)
        emptyStack.isHidden = true
        root.addSubview(emptyStack)
    }

    /// Says so in the middle of the window area when the desktop has no windows; nil hides the message.
    func showEmptyMessage(for desktopName: String?, contentFrameAX: CGRect, primaryHeight: CGFloat) {
        emptyStack.isHidden = desktopName == nil
        guard let desktopName else { return }
        emptyTitle.stringValue = "No windows on \(desktopName)"
        let content = cocoaRect(fromAX: contentFrameAX, primaryHeight: primaryHeight)
            .offsetBy(dx: -frame.minX, dy: -frame.minY)
        let size = emptyStack.fittingSize
        emptyStack.frame = CGRect(x: (content.midX - size.width / 2).rounded(), y: (content.midY - size.height / 2).rounded(),
                                  width: size.width, height: size.height)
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
        guard !floatsOverFullScreen else { return }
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
private final class DeskTabsBarPanel: NSPanel, NSMenuDelegate {
    let displayID: UInt32
    var onSelect: ((UInt32) -> Void)?
    var onKeyChanged: ((Bool) -> Void)?
    var onClose: ((UInt32) -> Void)?
    var onHoverEnter: ((UInt32, CGRect) -> Void)?
    var onHoverExit: ((UInt32) -> Void)?
    var onBarMouseExited: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((UInt32, Int?) -> Void)?
    var onKeyAction: ((TabBarKeyAction) -> Void)?
    var onSplitCommand: ((SplitCommand) -> Void)?
    var onToggleAppPicker: ((CGRect) -> Void)?
    var onDoubleClickEmpty: (() -> Void)?
    var onTogglePin: ((UInt32) -> Void)?
    var onDesktopCommand: ((DesktopCommand) -> Void)?
    var onContextMenuWillOpen: (() -> Void)?
    var onContextMenuDidClose: (() -> Void)?
    var onSetBarPosition: ((TabBarPosition) -> Void)?
    var onToggleAutoHide: (() -> Void)?
    var barAutoHides: (() -> Bool)?

    var isAppPickerOpen: Bool = false {
        didSet { newTabButton.isOn = isAppPickerOpen }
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
    private let documentView = DeskTabsFlippedDocumentView()
    private let splitGroupBackdrop = NSView()
    private let splitGroupDivider = NSView()
    private let desktopButton = DesktopSwitcherButton()
    private let newTabButton = DeskTabsBarButton(symbolName: "plus", label: "Open App in New Tab")
    private let splitButton = DeskTabsBarButton(symbolName: "rectangle.split.2x1", label: "Split View")
    private var tabs: [UInt32: DeskTabsTabView] = [:]
    private var currentFrames: [TabItemFrame] = []
    private var currentPinnedIDs: Set<UInt32> = []
    private var currentSplit: TabBarSplitState?
    private var position: TabBarPosition = .top
    private var isFullScreen = false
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
        // Unless this is set, macOS sends clicks on the clear space around the tabs to the window underneath.
        ignoresMouseEvents = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        // macOS would scale the bar as it comes and goes, on top of its own slide.
        animationBehavior = .none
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
        documentView.makeMenu = { [weak self] in self?.makeBarMenu() }
        documentView.onDoubleClick = { [weak self] in self?.onDoubleClickEmpty?() }
        scrollView.documentView = documentView
        scrollContainer.addSubview(scrollView)

        newTabButton.onClick = { [weak self] in
            guard let self, let anchor = self.anchorRectAX(for: self.newTabButton) else { return }
            self.onToggleAppPicker?(anchor)
        }
        newTabButton.toolTip = "Open App in New Tab"

        splitButton.onClick = { [weak self] in self?.onSplitCommand?(.toggle) }

        desktopButton.onCommand = { [weak self] command in self?.onDesktopCommand?(command) }
        desktopButton.onMenuWillOpen = { [weak self] in self?.onContextMenuWillOpen?() }
        desktopButton.onMenuDidClose = { [weak self] in self?.onContextMenuDidClose?() }

        let root = DeskTabsBarRootView()
        root.onMouseExited = { [weak self] in self?.onBarMouseExited?() }
        root.onBackgroundMouseDown = { [weak self] in self?.activateBar() }
        root.makeMenu = { [weak self] in self?.makeBarMenu() }
        root.onDoubleClick = { [weak self] in self?.onDoubleClickEmpty?() }
        root.addSubview(desktopButton)
        root.addSubview(scrollContainer)
        root.addSubview(newTabButton)
        root.addSubview(splitButton)
        contentView = root
    }

    /// The menu for the open space around the tabs.
    private func makeBarMenu() -> NSMenu {
        onContextMenuWillOpen?()
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(.sectionHeader(title: "Tab Bar Position"))
        for (title, choice) in [("Top", TabBarPosition.top), ("Bottom", .bottom), ("Left", .left), ("Right", .right)] {
            let item = ActionMenuItem(title) { [weak self] in self?.onSetBarPosition?(choice) }
            item.state = choice == position ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        // Over a full-screen window it hides either way.
        let hide = ActionMenuItem(isFullScreen ? "Automatically Hide Outside Full Screen" : "Automatically Hide Tab Bar") { [weak self] in
            self?.onToggleAutoHide?()
        }
        hide.state = barAutoHides?() == true ? .on : .off
        menu.addItem(hide)
        return menu
    }

    func menuDidClose(_ menu: NSMenu) { onContextMenuDidClose?() }

    var newTabAnchorAX: CGRect? {
        // Where the button ends up, if the bar is still sliding in.
        let origin = contentView?.bounds.origin ?? .zero
        contentView?.setBoundsOrigin(.zero)
        defer { contentView?.setBoundsOrigin(origin) }
        return anchorRectAX(for: newTabButton)
    }

    /// Shows the bar partway in from its screen edge. The panel itself stays put and clips what isn't in yet,
    /// so nothing strays onto a neighboring display.
    func slide(to shown: CGFloat) {
        let hidden = 1 - shown
        let origin = switch position {
        case .top: CGPoint(x: 0, y: (frame.height * hidden).rounded())
        case .bottom: CGPoint(x: 0, y: -(frame.height * hidden).rounded())
        case .left: CGPoint(x: (frame.width * hidden).rounded(), y: 0)
        case .right: CGPoint(x: -(frame.width * hidden).rounded(), y: 0)
        }
        contentView?.setBoundsOrigin(origin)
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
        onKeyChanged?(true)
    }

    override func resignKey() {
        super.resignKey()
        for tab in tabs.values { tab.isBarKey = false }
        onKeyChanged?(false)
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
        isFullScreen = state.isFullScreen
        currentSplit = state.split
        let isVertical = state.position.isVertical
        scrollView.horizontalScrollElasticity = isVertical ? .none : .allowed
        scrollView.verticalScrollElasticity = isVertical ? .allowed : .none

        let ids = state.items.map(\.id)
        let pinnedIDs = Set(state.items.filter(\.isPinned).map(\.id))
        currentPinnedIDs = pinnedIDs
        let splittable = state.isFullScreen ? 0 : state.items.count { !$0.isFullScreen }
        let canSplit = splittable >= 2 && !state.items.contains { $0.isActive && $0.isFullScreen }
        let trailingSize: CGFloat = isVertical
            ? TabBarLayout.verticalFooterHeight
            : TabBarLayout.newTabButtonWidth + TabBarLayout.splitButtonWidth
        desktopButton.configure(desktops: state.desktops, suggestedName: state.suggestedDesktopName,
                                here: state.moveDestinationsHere, elsewhere: state.otherDisplays)
        desktopButton.frame = TabBarLayout.switcherFrame(in: state.barFrame.size, position: state.position,
                                                         idealWidth: desktopButton.idealWidth)
        desktopButton.isHidden = state.isFullScreen
        let leadingSize = state.isFullScreen ? 0
            : TabBarLayout.leadingAccessoryLength(switcherFrame: desktopButton.frame, position: state.position)
        let computed = TabBarLayout.compute(ids: ids, in: state.barFrame, position: state.position,
                                            trailingAccessoryLength: trailingSize + leadingSize,
                                            pinnedIDs: pinnedIDs)
        currentFrames = computed.tabFrames
        let targetCocoa = cocoaRect(fromAX: computed.panelFrame, primaryHeight: primaryHeight)

        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        let bounds = CGRect(origin: .zero, size: targetCocoa.size)
        contentView?.frame = bounds
        if isVertical {
            let scrollHeight = max(0, bounds.height - trailingSize - leadingSize)
            scrollContainer.frame = CGRect(x: 0, y: leadingSize, width: bounds.width, height: scrollHeight)
            scrollView.frame = scrollContainer.bounds
            documentView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(computed.contentHeight, scrollHeight))
        } else {
            let scrollWidth = max(0, bounds.width - trailingSize - leadingSize)
            scrollContainer.frame = CGRect(x: leadingSize, y: 0, width: scrollWidth, height: bounds.height)
            scrollView.frame = scrollContainer.bounds
            documentView.frame = CGRect(x: 0, y: 0, width: max(computed.contentWidth, scrollWidth), height: bounds.height)
        }

        // Tab frames start after the switcher, so the trailing buttons are laid out in what's left and shifted back.
        let tabArea = CGSize(width: bounds.width - (isVertical ? 0 : leadingSize),
                             height: bounds.height - (isVertical ? leadingSize : 0))
        let shift = CGVector(dx: isVertical ? 0 : leadingSize, dy: isVertical ? leadingSize : 0)
        newTabButton.frame = TabBarLayout.newTabButtonFrame(
            in: tabArea,
            tabFrames: computed.tabFrames,
            scrolls: computed.scrolls,
            position: state.position,
            trailingReservedWidth: TabBarLayout.splitButtonWidth
        ).offsetBy(dx: shift.dx, dy: shift.dy)
        newTabButton.accentColor = accentColor
        newTabButton.isOn = isAppPickerOpen

        splitButton.frame = TabBarLayout.splitButtonFrame(
            in: tabArea,
            tabFrames: computed.tabFrames,
            scrolls: computed.scrolls,
            position: state.position
        ).offsetBy(dx: shift.dx, dy: shift.dy)
        splitButton.accentColor = accentColor
        splitButton.isEnabled = canSplit
        splitButton.isOn = state.split?.isActive == true || state.splitPicker != nil
        splitButton.toolTip = !canSplit && ids.count >= 2 ? "Exit full screen to use Split View"
            : !canSplit ? "Open a second window to use Split View"
            : splitButton.isOn ? "Exit Split View" : "Split View Side by Side"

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
            tab.canSplit = canSplit && !item.isFullScreen
            tab.canMove = !state.isFullScreen && !item.isFullScreen
            tab.isVertical = isVertical
            tab.moveDestinationsHere = state.moveDestinationsHere
            tab.moveDestinationsElsewhere = state.otherDisplays
            tab.suggestedDesktopName = state.suggestedDesktopName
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
            contentLength: isVertical ? documentView.bounds.height : documentView.bounds.width,
            viewportLength: viewportSize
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
              case let pairFrames = frames.filter({ split.pair.contains($0.id) }).map(\.frame), pairFrames.count == 2 else {
            splitGroupBackdrop.isHidden = true
            return
        }
        // Strip order, which differs from pane order when only the right pane is pinned.
        let first = pairFrames[0], second = pairFrames[1]
        let union = first.union(second)
        splitGroupBackdrop.frame = union
        if position.isVertical {
            splitGroupBackdrop.layer?.cornerRadius = 13
            let midY = (((first.maxY + second.minY) / 2) - union.minY).rounded()
            let dividerW: CGFloat = max(16, union.width - 20)
            splitGroupDivider.frame = CGRect(
                x: ((union.width - dividerW) / 2).rounded(),
                y: midY,
                width: dividerW,
                height: 1
            )
        } else {
            splitGroupBackdrop.layer?.cornerRadius = union.height / 2
            let midX = (((first.maxX + second.minX) / 2) - union.minX).rounded()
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
        onDragEnded?(d.windowID, nil)
    }

    private func makeTab(for windowID: UInt32) -> DeskTabsTabView {
        let tab = DeskTabsTabView(windowID: windowID)
        tab.accentColor = accentColor
        tab.isBarKey = isKeyWindow
        tab.onClick = { [weak self] id in self?.onSelect?(id) }
        tab.onSplitCommand = { [weak self] command in self?.onSplitCommand?(command) }
        tab.onClose = { [weak self] id in self?.onClose?(id) }
        tab.onTogglePin = { [weak self] id in self?.onTogglePin?(id) }
        tab.onDesktopCommand = { [weak self] command in self?.onDesktopCommand?(command) }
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
        if let split = currentSplit, split.pair.leftID == windowID || split.pair.rightID == windowID {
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

        guard let newTarget = TabBarLayout.dropIndex(forMid: isVertical ? tab.frame.midY : tab.frame.midX,
                                                     isVertical: isVertical,
                                                     restingFrames: d.restingFrames,
                                                     draggingID: windowID,
                                                     split: currentSplit?.pair,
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
               split.pair.leftID != windowID, split.pair.rightID != windowID,
               let lf = reordered.first(where: { $0.id == split.pair.leftID })?.frame,
               let rf = reordered.first(where: { $0.id == split.pair.rightID })?.frame {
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

private final class DeskTabsFlippedDocumentView: NSView {
    var onBackgroundMouseDown: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    override var isFlipped: Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        onBackgroundMouseDown?()
    }
}

private final class DeskTabsBarRootView: NSView {
    var onMouseExited: (() -> Void)?
    var onBackgroundMouseDown: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var makeMenu: (() -> NSMenu?)?
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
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
private final class DeskTabsTabView: NSView, NSMenuDelegate {
    let windowID: UInt32
    var onClick: ((UInt32) -> Void)?
    var onSplitCommand: ((SplitCommand) -> Void)?
    var onClose: ((UInt32) -> Void)?
    var onTogglePin: ((UInt32) -> Void)?
    var onDesktopCommand: ((DesktopCommand) -> Void)?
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
    /// False over a full-screen window and for its own tab.
    var canMove = true
    var moveDestinationsHere: TabMoveDestinations?
    var moveDestinationsElsewhere: [TabMoveDestinations] = []
    var suggestedDesktopName = ""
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
                onSplitCommand?(.pair(windowID: windowID, side: .right))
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
        let moveItem = NSMenuItem(title: "Move to Desktop", action: nil, keyEquivalent: "")
        if canMove {
            moveItem.submenu = makeMoveMenu()
        } else {
            moveItem.title = "Move to Desktop (Exit Full Screen First)"
            moveItem.isEnabled = false
        }
        menu.addItem(moveItem)
        menu.addItem(.separator())

        let perform: (SplitCommand) -> Void = { [weak self] command in self?.onSplitCommand?(command) }
        if splitPane != nil {
            SplitMenuItem.arrangementItems(perform: perform).forEach(menu.addItem)
        } else if canSplit {
            menu.addItem(SplitMenuItem("Open in Split View", .pickPartner(windowID: windowID), perform: perform))
            if !isActiveTab {
                menu.addItem(SplitMenuItem("Split Left of Active Tab", .pair(windowID: windowID, side: .left), perform: perform))
                menu.addItem(SplitMenuItem("Split Right of Active Tab", .pair(windowID: windowID, side: .right), perform: perform))
            }
        }
        if let last = menu.items.last, !last.isSeparatorItem {
            menu.addItem(.separator())
        }
        let closeItem = NSMenuItem(title: "Close Window", action: #selector(menuClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    private func makeMoveMenu() -> NSMenu {
        let menu = NSMenu()
        let windowID = windowID
        let suggested = suggestedDesktopName, perform = onDesktopCommand
        let newDesktop = ActionMenuItem("New Desktop…") {
            guard let name = DesktopNamePrompt.newDesktop(suggested: suggested, returnsFocus: true) else { return }
            perform?(.moveTabToNew(windowID: windowID, name: name))
        }
        TabMoveDestinations.menuItems(here: moveDestinationsHere, elsewhere: moveDestinationsElsewhere, extra: [newDesktop]) {
            perform?(.moveTab(windowID: windowID, to: $0))
        }.forEach(menu.addItem)
        return menu
    }

    func menuDidClose(_ menu: NSMenu) {
        onContextMenuDidClose?()
    }

    @objc private func menuTogglePin() { onTogglePin?(windowID) }
    @objc private func menuClose() { onClose?(windowID) }
}

// MARK: - Icon buttons at the end of the tab bar

@MainActor
private final class DeskTabsBarButton: PressableView {
    /// Tinted with the accent color while the thing this button opens is showing.
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            setAccessibilityValue(isOn ? "on" : "off")
            updateAppearance()
        }
    }

    private let iconView = NSImageView()

    init(symbolName: String, label: String) {
        super.init(accessibilityLabel: label)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)
        updateAppearance()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        iconView.frame = bounds
        noteFocusRingMaskChanged()
    }

    override func updateAppearance() {
        iconView.contentTintColor = applyBarButtonStyle(isOn: isOn)
    }
}

// MARK: - Split commands shared by the tab and divider menus

@MainActor
private final class SplitMenuItem: NSMenuItem {
    private let command: SplitCommand
    private let perform: (SplitCommand) -> Void

    init(_ title: String, _ command: SplitCommand, perform: @escaping (SplitCommand) -> Void) {
        self.command = command
        self.perform = perform
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { perform(command) }

    /// Items for a window pair that is already split.
    static func arrangementItems(perform: @escaping (SplitCommand) -> Void) -> [NSMenuItem] {
        [
            SplitMenuItem("Swap Split Panes", .swapPanes, perform: perform),
            SplitMenuItem("Reset Split to 50 / 50", .resetRatio, perform: perform),
            SplitMenuItem("Unsplit View", .unsplit, perform: perform),
        ]
    }
}

// MARK: - Interactive split-view resize divider

@MainActor
private final class DeskTabsSplitDividerPanel: NSPanel {
    let displayID: UInt32
    var onCommand: ((SplitCommand) -> Void)?

    var accentColor: NSColor = .systemBlue {
        didSet { dividerView.accentColor = accentColor }
    }

    private static let hitWidth: CGFloat = 14
    var isDragging: Bool { dividerView.isDragging }

    private let dividerView = DeskTabsSplitDividerView()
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
        dividerView.onCommand = { [weak self] command in self?.onCommand?(command) }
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
        onCommand?(.drag(ratio: ratio, finished: finished))
    }
}

@MainActor
private final class DeskTabsSplitDividerView: NSView {
    var onDragMoved: ((CGFloat) -> Void)?
    var onDragEnded: ((CGFloat) -> Void)?
    var onCommand: ((SplitCommand) -> Void)?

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
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Split View divider")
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
            onCommand?(.resetRatio)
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
        SplitMenuItem.arrangementItems { [weak self] command in self?.onCommand?(command) }.forEach(menu.addItem)
        return menu
    }

    override func accessibilityPerformIncrement() -> Bool { onCommand?(.nudge(.right)); return true }
    override func accessibilityPerformDecrement() -> Bool { onCommand?(.nudge(.left)); return true }
}

// MARK: - Split-view window picker shown in the open right pane

@MainActor
private final class DeskTabsSplitPickerPanel: NSPanel {
    let displayID: UInt32
    var onSelectCandidate: ((UInt32) -> Void)?
    var onOpenAppForSplit: (() -> Void)?
    var onCancel: (() -> Void)?

    var accentColor: NSColor = .systemBlue {
        didSet { pickerView.accentColor = accentColor }
    }

    private let pickerView = DeskTabsSplitPickerView()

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

    func apply(state: TabBarSplitPickerState, primaryHeight: CGFloat, keepsFrame: Bool) {
        if !keepsFrame { place(at: state.pickerFrame, primaryHeight: primaryHeight) }
        pickerView.configure(candidates: state.candidates)
    }

    func place(at frameAX: CGRect, primaryHeight: CGFloat) {
        let targetCocoa = cocoaRect(fromAX: frameAX, primaryHeight: primaryHeight)
        if frame != targetCocoa {
            setFrame(targetCocoa, display: true)
        }
        pickerView.frame = CGRect(origin: .zero, size: targetCocoa.size)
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
private final class DeskTabsSplitPickerView: NSView {
    var onSelect: ((UInt32) -> Void)?
    var onOpenApp: (() -> Void)?
    var onCancel: (() -> Void)?
    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }

    private static let rowHeight: CGFloat = 56
    private static let cardPadding: CGFloat = 8
    private static let maxCardWidth: CGFloat = 380

    private let backdropView = NSVisualEffectView()
    private let borderOverlay = NSView()
    private let closeButton = DeskTabsPickerCloseButton()
    private let cardView = NSView()
    private let scrollView = NSScrollView()
    private let documentView = DeskTabsFlippedDocumentView()
    private var rows: [DeskTabsSplitPickerRowView] = []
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
            let row = DeskTabsSplitPickerRowView(item: item)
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
        let openAppRow = DeskTabsSplitPickerRowView(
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
private final class DeskTabsPickerCloseButton: PressableView {
    private let iconView = NSImageView()

    init() {
        super.init(accessibilityLabel: "Cancel Split View")
        layer?.cornerRadius = 12
        iconView.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        iconView.imageAlignment = .alignCenter
        addSubview(iconView)
        updateAppearance()
    }

    override func layout() {
        super.layout()
        iconView.frame = bounds
        noteFocusRingMaskChanged()
    }

    override func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let alpha: CGFloat = isPressed ? (isDark ? 0.20 : 0.14) : isHovered ? (isDark ? 0.12 : 0.08) : 0
            layer?.backgroundColor = (isDark ? NSColor.white : .black).withAlphaComponent(alpha).cgColor
            iconView.contentTintColor = isPressed || isHovered ? .labelColor : .secondaryLabelColor
        }
    }
}

@MainActor
private final class DeskTabsSplitPickerRowView: NSView {
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    var isHighlightedRow: Bool = false { didSet { if isHighlightedRow != oldValue { updateAppearance() } } }

    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var isPressed = false
    private var tracking: NSTrackingArea?

    convenience init(item: TabBarItemState) {
        let subtitle = [item.appName, item.tabLabel].first { !$0.isEmpty && $0 != item.displayTitle } ?? ""
        self.init(icon: item.appIcon, title: item.displayTitle, subtitle: subtitle)
        iconView.imageScaling = .scaleProportionallyUpOrDown
    }

    convenience init(symbolName: String, title: String, subtitle: String) {
        self.init(icon: NSImage(systemSymbolName: symbolName, accessibilityDescription: nil), title: title, subtitle: subtitle)
        iconView.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        iconView.contentTintColor = .labelColor
        iconView.imageAlignment = .alignCenter
    }

    private init(icon: NSImage?, title: String, subtitle: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)")

        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 8
        iconBadge.layer?.masksToBounds = true
        addSubview(iconBadge)
        iconView.image = icon
        iconBadge.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        for label in [titleLabel, subtitleLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.cell?.truncatesLastVisibleLine = true
            addSubview(label)
        }

        updateAppearance()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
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

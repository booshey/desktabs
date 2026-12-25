import AppKit
import Combine
import DeskTabsCore
import os
import SwiftUI

let log = Logger(subsystem: "app.desktabs", category: "app")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var statusItem: NSStatusItem!
    private let grantItem = NSMenuItem(title: "Grant Accessibility…", action: #selector(grantAccessibility), keyEquivalent: "")
    private let grantSeparator = NSMenuItem.separator()
    private let toggleItem = NSMenuItem(title: "DeskTabs Active", action: #selector(toggleEnabled), keyEquivalent: "")
    private let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")

    private let settings = Settings()
    private let diagnostics = Diagnostics()
    private let windows = WindowController()
    private let feedback = Feedback()
    private let tabBar = TabBarController()
    private let multitouchWatcher = MultitouchDeviceWatcher()
    private let updater = Updater()

    private var controller: DeskTabsController?
    private var tap: EventTapService?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: PermissionsOnboardingWindowController?
    private var cancellables: Set<AnyCancellable> = []
    private var servicesStarted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = MenuBarIcon.glyph()

        let menu = NSMenu()
        menu.addItem(grantItem)
        menu.addItem(grantSeparator)
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit DeskTabs", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        updateMenuState()

        if PermissionsOnboarding.isTrusted(prompt: false) {
            trusted()
            if PermissionsOnboarding.shouldShowOnLaunch {
                showOnboarding()
            }
        } else {
            setWarning(true)
            showOnboarding()
            PermissionsOnboarding.waitUntilTrusted { [weak self] in self?.trusted() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onboardingWindow?.applicationWillTerminate()
        multitouchWatcher.stop()
        controller?.quit()
        tabBar.hideAll()
        windows.restoreEnhancedUI()
    }

    // MARK: - Startup

    private func trusted() {
        setWarning(false)
        startServices()
    }

    private func startServices() {
        guard !servicesStarted else { return }
        servicesStarted = true

        windows.restoreEnhancedUIAfterCrash()

        let ctrl = DeskTabsController(windows: windows, barPosition: { [settings] in settings.barPosition },
                                      barAutoHides: { [settings] in settings.barAutoHides }, feedback: feedback)
        controller = ctrl

        let eventTap = EventTapService()
        tap = eventTap

        ctrl.onKeyTarget = { [weak eventTap] inDeskTabs in
            eventTap?.setKeyTarget(inDeskTabs)
        }
        ctrl.onBarUpdate = { [weak tabBar] displays in
            tabBar?.update(displays: displays)
        }
        ctrl.onSwipeBegan = { [weak tabBar] in
            tabBar?.hidePreview()
        }
        ctrl.onOpenAppPicker = { [weak tabBar] displayID in
            tabBar?.openAppPicker(onDisplay: displayID)
        }
        ctrl.onLaunchFailed = { [weak self] failure in
            self?.showLaunchFailure(failure)
        }
        ctrl.onOpenQuickSwitcher = { [weak tabBar] displayID in
            tabBar?.openQuickSwitcher(onDisplay: displayID)
        }

        ctrl.onEmptyDesktop = { [weak tabBar] displayID in
            tabBar?.focusBar(onDisplay: displayID)
        }

        tabBar.onBarKeyChanged = { [weak ctrl] isKey, displayID in
            ctrl?.barKeyChanged(isKey, onDisplay: displayID)
        }

        tabBar.onSetBarPosition = { [settings] in settings.barPosition = $0 }
        tabBar.onToggleAutoHide = { [settings] in settings.barAutoHides.toggle() }
        tabBar.slideWindows = { [weak ctrl] isRevealed, shown, displayID in
            ctrl?.slideWindows(barRevealed: isRevealed, from: shown, onDisplay: displayID)
        }

        tabBar.onSelectWindow = { [weak ctrl] windowID, displayID in
            _ = ctrl?.select(windowID: windowID, onDisplay: displayID)
        }
        tabBar.onCloseWindow = { [weak ctrl] windowID, displayID in
            _ = ctrl?.closeWindow(windowID: windowID, onDisplay: displayID)
        }
        tabBar.onReorderWindow = { [weak ctrl] windowID, destination, displayID in
            _ = ctrl?.move(windowID: windowID, toIndex: destination, onDisplay: displayID)
        }
        tabBar.onKeyAction = { [weak ctrl] action, displayID in
            _ = ctrl?.handleBarKey(action, onDisplay: displayID)
        }
        tabBar.onSplitCommand = { [weak ctrl] command, displayID in
            ctrl?.performSplit(command, onDisplay: displayID)
        }
        tabBar.onOpenApp = { [weak ctrl] url, mode, displayID in
            ctrl?.openApp(at: url, mode: mode, onDisplay: displayID)
        }
        tabBar.onTogglePin = { [weak ctrl] windowID, displayID in
            _ = ctrl?.togglePin(windowID: windowID, onDisplay: displayID)
        }
        tabBar.onDesktopCommand = { [weak ctrl] command, displayID in
            ctrl?.performDesktop(command, onDisplay: displayID)
        }
        tabBar.titleLookup = { [weak ctrl] windowID in
            ctrl?.windowTitle(for: windowID)
        }

        eventTap.onToggle = { [weak self] in
            self?.toggleEnabled()
        }
        eventTap.onTabHotkey = { [weak ctrl] action in
            _ = ctrl?.perform(action)
        }
        eventTap.onMouseUp = { [weak ctrl] in
            ctrl?.mouseUp()
        }
        eventTap.onSwipe = { [weak ctrl] event, point in
            ctrl?.swipe(event, at: point)
        }

        let tapStarted = eventTap.start()
        diagnostics.update(eventTapRunning: tapStarted)

        multitouchWatcher.onChange = { [weak eventTap] in
            eventTap?.restartTouches()
        }
        multitouchWatcher.start()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak ctrl] _ in
            MainActor.assumeIsolated { ctrl?.displaysChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                          object: nil, queue: .main) { [weak eventTap] _ in
            MainActor.assumeIsolated { eventTap?.restartTouches() }
        }
        // The display can sleep and lock without the Mac sleeping, and then didWake never comes.
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak ctrl] _ in
                MainActor.assumeIsolated { ctrl?.displaysChanged() }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"),
                                                            object: nil, queue: .main) { [weak ctrl] _ in
            MainActor.assumeIsolated { ctrl?.displaysChanged() }
        }

        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        applySettings()
    }

    private func showLaunchFailure(_ failure: LaunchFailure) {
        let name = failure.url.deletingPathExtension().lastPathComponent
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "macOS couldn’t open “\(name)”"
        alert.informativeText = "\(failure.reason)\n\nIf it keeps failing, open \(name) from Finder to see whether it needs an update or permission."
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            controller?.openApp(at: failure.url, mode: failure.mode, onDisplay: failure.displayID)
        }
    }

    private func applySettings() {
        feedback.hapticsEnabled = settings.haptics
        tabBar.accentColor = settings.highlightColor.nsColor
        tabBar.barAutoHides = settings.barAutoHides
        statusItem.isVisible = settings.showMenuBarIcon || !PermissionsOnboarding.isTrusted(prompt: false)
        tap?.update(settings.tapSettings)
        controller?.setOn(settings.enabled)
        controller?.settingsChanged()
        updateMenuState()
    }

    private func updateMenuState() {
        toggleItem.state = settings.enabled ? .on : .off
        if let s = settings.toggleShortcut {
            toggleItem.keyEquivalent = s.menuKey
            toggleItem.keyEquivalentModifierMask = s.menuModifiers
        } else {
            toggleItem.keyEquivalent = ""
            toggleItem.keyEquivalentModifierMask = []
        }
    }

    private func setWarning(_ missing: Bool) {
        grantItem.isHidden = !missing
        grantSeparator.isHidden = !missing
        statusItem.isVisible = settings.showMenuBarIcon || missing
        statusItem.button?.contentTintColor = missing ? .systemOrange : nil
        diagnostics.run()
    }

    // MARK: - Menu actions

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem === updateItem else { return true }
        updateItem.title = updater.menuTitle
        return updater.canCheckForUpdates
    }

    @objc private func grantAccessibility() {
        showOnboarding()
    }

    private func showOnboarding() {
        if onboardingWindow == nil {
            onboardingWindow = PermissionsOnboardingWindowController(diagnostics: diagnostics) { [weak self] in
                guard let self else { return }
                if PermissionsOnboarding.isTrusted(prompt: false) {
                    self.trusted()
                }
            }
        }
        onboardingWindow?.show()
    }

    @objc private func toggleEnabled() {
        settings.enabled.toggle()
    }

    @objc private func checkForUpdates() {
        updater.checkForUpdates()
    }

    @objc private func openSettings() {
        if let window = settingsWindow {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: SettingsView(settings: settings, diagnostics: diagnostics, updater: updater))
        let window = AboveTabBarWindow(contentViewController: host)
        window.title = "DeskTabs Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        settingsWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - Helpers

    static func focusedWindow() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var ref: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &ref)
        if result == .success, let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
            return AX.element(ref as! AXUIElement, kAXFocusedWindowAttribute)
        }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
    }
}

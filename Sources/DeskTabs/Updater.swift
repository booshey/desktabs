import AppKit
import Combine
import Sparkle

/// Finds, downloads and installs new versions of DeskTabs with Sparkle.
@MainActor
final class Updater: NSObject, ObservableObject {
    private static let releasesPageURL = URL(string: "https://github.com/booshey/desktabs/releases")!

    /// The version Sparkle found on its own schedule and is waiting for the user to look at.
    private(set) var waitingVersion: String?
    /// Why this copy can't update itself, or nil if it can.
    private(set) var unavailableReason: String?
    private var updater: SPUUpdater?
    private var cancellables: Set<AnyCancellable> = []

    override init() {
        super.init()
        // bundle.sh leaves the feed out of development builds, so they aren't replaced by the released app.
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            unavailableReason = "This is a development build. Released versions of DeskTabs update themselves."
            return
        }

        let driver = UserDriver(hostBundle: .main, delegate: self)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
        do {
            try updater.start()
        } catch {
            log.error("updater didn't start: \(error.localizedDescription, privacy: .public)")
            unavailableReason = error.localizedDescription
            return
        }
        self.updater = updater

        // Sparkle's own windows change these too.
        updater.publisher(for: \.automaticallyChecksForUpdates).map { _ in }
            .merge(with: updater.publisher(for: \.automaticallyDownloadsUpdates).map { _ in })
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// False while Sparkle checks for or downloads an update in the background.
    var canCheckForUpdates: Bool { updater?.canCheckForUpdates ?? true }

    /// Says why the menu item is disabled when it is.
    var menuTitle: String {
        if !canCheckForUpdates { return "Checking for Updates…" }
        return waitingVersion.map { "Update to DeskTabs \($0)…" } ?? "Check for Updates…"
    }

    var checksAutomatically: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { updater?.automaticallyChecksForUpdates = newValue }
    }

    var installsAutomatically: Bool {
        get { updater?.automaticallyDownloadsUpdates ?? false }
        set { updater?.automaticallyDownloadsUpdates = newValue }
    }

    /// Also brings an update that is already waiting to the front.
    func checkForUpdates() {
        if let updater {
            updater.checkForUpdates()
        } else {
            showUnavailable()
        }
    }

    private func showUnavailable() {
        let alert = NSAlert()
        alert.messageText = "This copy of DeskTabs can’t update itself"
        alert.informativeText = "\(unavailableReason ?? "")\n\nYou can download the latest version from GitHub."
        alert.addButton(withTitle: "Open GitHub Releases")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(Self.releasesPageURL) }
    }
}

// DeskTabs has no Dock icon, so Sparkle opens scheduled updates behind other windows. The menu points them out.
extension Updater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !state.userInitiated { waitingVersion = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() {
        waitingVersion = nil
    }
}

/// Sparkle's standard windows, except that its modal alerts open from a run loop block. Opened from the main
/// queue, where Sparkle calls these, an alert would hold up that queue, and tab hotkeys with it, until it closes.
private final class UserDriver: SPUStandardUserDriver {
    override func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        onRunLoop { super.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement) }
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        onRunLoop { super.showUpdaterError(error, acknowledgement: acknowledgement) }
    }

    private func onRunLoop(_ show: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { show() } }
    }
}

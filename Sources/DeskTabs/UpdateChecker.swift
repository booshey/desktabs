import AppKit
import DeskTabsCore
import Foundation

/// Checks GitHub Releases for a newer version of DeskTabs and presents a native update alert.
@MainActor
final class UpdateChecker {
    private static let releasesPageURL = URL(string: "https://github.com/booshey/desktabs/releases")!
    private static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/booshey/desktabs/releases/latest")!

    /// Called when a check starts and when its result is ready to show.
    var onCheckingChanged: (() -> Void)?

    private(set) var isChecking = false {
        didSet { onCheckingChanged?() }
    }
    private var openAlert: NSAlert?

    func checkForUpdates() {
        if let openAlert {
            NSApp.activate()
            openAlert.window.makeKeyAndOrderFront(nil)
            return
        }
        guard !isChecking else { return }
        isChecking = true

        let currentVersion = Self.currentVersionString()
        Task {
            let result = await Self.fetchOutcome(currentVersion: currentVersion)
            // A modal alert opened from this task would hold up the main queue, and tab hotkeys with it,
            // until it closes. Opened from a run loop block, it doesn't.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    self.isChecking = false
                    self.show(result)
                }
            }
        }
    }

    private static func fetchOutcome(currentVersion: String) async -> Result<UpdateCheckOutcome, UpdateCheckFailure> {
        var request = URLRequest(url: latestReleaseAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DeskTabs/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.unreadableResponse) }
            return UpdateCheckOutcome.evaluate(currentVersionString: currentVersion, statusCode: http.statusCode, body: data)
        } catch {
            return .failure(.connection(error.localizedDescription))
        }
    }

    private static func currentVersionString() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1"
    }

    // MARK: - Alerts

    private func show(_ result: Result<UpdateCheckOutcome, UpdateCheckFailure>) {
        switch result {
        case let .success(.updateAvailable(release, current, latest)):
            showUpdateAvailable(release: release, current: current, latest: latest)
        case let .success(.upToDate(current)):
            _ = runAlert(.informational, title: "You’re up to date",
                         text: "DeskTabs \(current) is the latest version.", buttons: ["OK"])
        case let .failure(failure):
            log.error("update check failed: \(failure.message, privacy: .public)")
            showFailure(failure)
        }
    }

    private func showUpdateAvailable(release: GitHubRelease, current: ReleaseVersion, latest: ReleaseVersion) {
        let response = runAlert(.informational, title: "DeskTabs \(latest) is available",
                                text: "You’re currently running DeskTabs \(current).",
                                buttons: ["Download Update", "View on GitHub", "Later"])
        switch response {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(release.preferredDownloadURL)
        case .alertSecondButtonReturn: NSWorkspace.shared.open(release.htmlURL)
        default: break
        }
    }

    private func showFailure(_ failure: UpdateCheckFailure) {
        let response = runAlert(.warning, title: "Couldn’t check for updates",
                                text: "\(failure.message)\n\nTry again, or look for new versions on GitHub.",
                                buttons: ["Try Again", "Open GitHub Releases", "Cancel"])
        switch response {
        case .alertFirstButtonReturn: checkForUpdates()
        case .alertSecondButtonReturn: NSWorkspace.shared.open(Self.releasesPageURL)
        default: break
        }
    }

    private func runAlert(_ style: NSAlert.Style, title: String, text: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        openAlert = alert
        defer { openAlert = nil }
        NSApp.activate()
        return alert.runModal()
    }
}

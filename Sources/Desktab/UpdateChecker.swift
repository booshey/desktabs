import AppKit
import DesktabCore
import Foundation

/// Checks GitHub Releases for a newer version of Desktab and presents a native update alert.
@MainActor
final class UpdateChecker {
    static let releasesPageURL = URL(string: "https://github.com/booshey/desktab/releases")!
    private static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/booshey/desktab/releases/latest")!

    private var isChecking = false

    func checkForUpdates() {
        guard !isChecking else { return }
        isChecking = true

        let currentVersion = Self.currentVersionString()
        Task { [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }
            await self.performCheck(currentVersion: currentVersion)
        }
    }

    private func performCheck(currentVersion: String) async {
        var request = URLRequest(url: Self.latestReleaseAPIURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Desktab/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                showError("Unexpected response from GitHub.")
                return
            }

            if http.statusCode == 404 {
                showNoReleasesYet(currentVersion: currentVersion)
                return
            }

            guard (200..<300).contains(http.statusCode) else {
                showError("GitHub returned HTTP \(http.statusCode).")
                return
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard let outcome = UpdateCheckOutcome.evaluate(currentVersionString: currentVersion, release: release) else {
                showError("Couldn’t compare version \(currentVersion) with release tag \(release.tagName).")
                return
            }

            switch outcome {
            case let .updateAvailable(release, current, latest):
                showUpdateAvailable(release: release, current: current, latest: latest)
            case let .upToDate(current, _):
                showUpToDate(current: current)
            }
        } catch {
            log.error("update check failed: \(error.localizedDescription, privacy: .public)")
            showError(error.localizedDescription)
        }
    }

    private static func currentVersionString() -> String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1"
    }

    private func showUpdateAvailable(release: GitHubRelease, current: ReleaseVersion, latest: ReleaseVersion) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Desktab \(latest) is available"

        var info = "You’re currently running Desktab \(current)."
        if let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            let preview = notes.count > 420 ? String(notes.prefix(420)) + "…" : notes
            info += "\n\n\(preview)"
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Download Update")
        alert.addButton(withTitle: "View on GitHub")
        alert.addButton(withTitle: "Later")

        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(release.preferredDownloadURL)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(release.htmlURL)
        default:
            break
        }
    }

    private func showUpToDate(current: ReleaseVersion) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "You’re up to date"
        alert.informativeText = "Desktab \(current) is the latest version."
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    private func showNoReleasesYet(currentVersion: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "No releases published yet"
        alert.informativeText = "You’re running Desktab \(currentVersion). Published releases will appear on GitHub."
        alert.addButton(withTitle: "Open GitHub Releases")
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Self.releasesPageURL)
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t check for updates"
        alert.informativeText = "\(message)\n\nYou can check for new versions directly on GitHub Releases."
        alert.addButton(withTitle: "Open GitHub Releases")
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Self.releasesPageURL)
        }
    }
}

import Foundation

public enum UpdateCheckFailure: Error, Equatable, Sendable {
    /// GitHub answers 404 both when nothing is released and when the repository is private.
    case noPublicRelease
    case httpStatus(Int)
    case unreadableResponse
    case incomparable(current: String, tag: String)
    case connection(String)

    /// What happened, as a sentence for the alert.
    public var message: String {
        switch self {
        case .noPublicRelease:
            "GitHub doesn’t show a public release of DeskTabs."
        case let .httpStatus(status):
            "GitHub returned an error (HTTP \(status))."
        case .unreadableResponse:
            "GitHub’s reply wasn’t release information DeskTabs could read."
        case let .incomparable(current, tag):
            "DeskTabs couldn’t compare your version, \(current), with the latest release, \(tag)."
        case let .connection(reason):
            reason
        }
    }
}

public enum UpdateCheckOutcome: Equatable, Sendable {
    case updateAvailable(GitHubRelease, current: ReleaseVersion, latest: ReleaseVersion)
    case upToDate(current: ReleaseVersion)

    public static func evaluate(currentVersionString: String, release: GitHubRelease) -> UpdateCheckOutcome? {
        guard let current = ReleaseVersion(currentVersionString),
              let latest = ReleaseVersion(release.tagName) else { return nil }
        if latest > current {
            return .updateAvailable(release, current: current, latest: latest)
        }
        return .upToDate(current: current)
    }

    /// Interprets GitHub's "latest release" response.
    public static func evaluate(
        currentVersionString: String,
        statusCode: Int,
        body: Data
    ) -> Result<UpdateCheckOutcome, UpdateCheckFailure> {
        if statusCode == 404 { return .failure(.noPublicRelease) }
        guard (200..<300).contains(statusCode) else { return .failure(.httpStatus(statusCode)) }
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: body) else {
            return .failure(.unreadableResponse)
        }
        guard let outcome = evaluate(currentVersionString: currentVersionString, release: release) else {
            return .failure(.incomparable(current: currentVersionString, tag: release.tagName))
        }
        return .success(outcome)
    }
}

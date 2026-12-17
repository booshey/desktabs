import Foundation

/// Semantic-style release version parsed from a bundle version or GitHub tag (e.g. `0.1`, `v0.2.0`, `1.0.0-beta.1`).
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let components: [Int]
    public let prerelease: String?

    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard !coreParts.isEmpty else { return nil }

        var parsed: [Int] = []
        parsed.reserveCapacity(coreParts.count)
        for segment in coreParts {
            guard !segment.isEmpty, let value = Int(segment), value >= 0 else { return nil }
            parsed.append(value)
        }

        self.components = parsed
        self.prerelease = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
    }

    public var description: String {
        let base = components.map(String.init).joined(separator: ".")
        if let prerelease { return "\(base)-\(prerelease)" }
        return base
    }

    public static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        compareCore(lhs.components, rhs.components) == .orderedSame && lhs.prerelease == rhs.prerelease
    }

    public func hash(into hasher: inout Hasher) {
        var normalized = components
        while normalized.count > 1, normalized.last == 0 { normalized.removeLast() }
        hasher.combine(normalized)
        hasher.combine(prerelease)
    }

    public static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        let core = compareCore(lhs.components, rhs.components)
        if core != .orderedSame { return core == .orderedAscending }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (.some, nil): return true   // 1.0.0-beta.1 < 1.0.0
        case (nil, .some): return false
        case let (.some(a), .some(b)):
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    private static func compareCore(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }
}

public struct GitHubReleaseAsset: Decodable, Equatable, Sendable {
    public let name: String
    public let size: Int
    public let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case browserDownloadURL = "browser_download_url"
    }

    public init(name: String, size: Int, browserDownloadURL: URL) {
        self.name = name
        self.size = size
        self.browserDownloadURL = browserDownloadURL
    }
}

public struct GitHubRelease: Decodable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let htmlURL: URL
    public let body: String?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case body
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        htmlURL: URL,
        body: String? = nil,
        assets: [GitHubReleaseAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.htmlURL = htmlURL
        self.body = body
        self.assets = assets
    }

    /// Prefers a `.dmg` bundle, then a `.zip` bundle, falling back to the GitHub release page.
    public var preferredDownloadURL: URL {
        if let dmg = assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") }) {
            return dmg.browserDownloadURL
        }
        if let zip = assets.first(where: { $0.name.lowercased().hasSuffix(".zip") }) {
            return zip.browserDownloadURL
        }
        return htmlURL
    }
}

public enum UpdateCheckOutcome: Equatable, Sendable {
    case updateAvailable(GitHubRelease, current: ReleaseVersion, latest: ReleaseVersion)
    case upToDate(current: ReleaseVersion, latest: ReleaseVersion)

    public static func evaluate(currentVersionString: String, release: GitHubRelease) -> UpdateCheckOutcome? {
        guard let current = ReleaseVersion(currentVersionString),
              let latest = ReleaseVersion(release.tagName) else { return nil }
        if latest > current {
            return .updateAvailable(release, current: current, latest: latest)
        }
        return .upToDate(current: current, latest: latest)
    }
}

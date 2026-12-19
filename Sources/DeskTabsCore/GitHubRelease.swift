import Foundation

public struct GitHubReleaseAsset: Decodable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: URL

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }

    public init(name: String, browserDownloadURL: URL) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
    }
}

/// The parts of a GitHub Releases API response that DeskTabs uses.
public struct GitHubRelease: Decodable, Equatable, Sendable {
    public let tagName: String
    public let htmlURL: URL
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case assets
    }

    public init(tagName: String, htmlURL: URL, assets: [GitHubReleaseAsset] = []) {
        self.tagName = tagName
        self.htmlURL = htmlURL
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

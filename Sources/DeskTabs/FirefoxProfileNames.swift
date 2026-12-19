import Foundation
import SQLite3

/// The names of the user's Firefox profiles, read from Firefox's own profile list.
///
/// Firefox puts the profile name last in a window title ("Inbox — Work") with nothing to tell it from a page
/// title that contains " — ", so `BrowserLabel` reads a title segment as a profile only when it is one of these.
/// Firefox keeps the list in `Profile Groups/<id>.sqlite` in its Application Support folder, in a `Profiles`
/// table, and only shows a profile in the title once there are several.
@MainActor
enum FirefoxProfileNames {
    /// Firefox, Developer Edition and Nightly share one Application Support folder.
    private static let bundleIDs: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
    ]
    private static let profileGroupsPath = "Firefox/Profile Groups"
    /// How often the profile list is checked for changes. Profiles are added and renamed rarely.
    private static let recheckInterval: TimeInterval = 5

    private static var names: [String] = []
    private static var lastFingerprint: [String] = []
    private static var lastCheck = -TimeInterval.infinity

    /// The profile names for the browser with `bundleID`; empty for a browser whose list DeskTabs cannot read.
    static func names(forBundleID bundleID: String?) -> [String] {
        guard let bundleID, bundleIDs.contains(bundleID) else { return [] }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastCheck >= recheckInterval else { return names }
        lastCheck = now
        guard let directory = profileGroupsDirectory else { return names }
        let files = storeFiles(in: directory)
        let fingerprint = files.map(Self.fingerprint(of:))
        guard fingerprint != lastFingerprint else { return names }
        let perStore = files.filter { $0.pathExtension == "sqlite" }.map(readNames(fromStore:))
        names = perStore.flatMap { $0 ?? [] }
        // A store caught mid-write can fail to read, so only a complete read settles this fingerprint.
        if !perStore.contains(nil) { lastFingerprint = fingerprint }
        return names
    }

    private static var profileGroupsDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(profileGroupsPath, isDirectory: true)
    }

    /// The stores and their write-ahead logs, which hold changes Firefox has not yet folded into the store.
    nonisolated static func storeFiles(in directory: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents
            .filter { $0.pathExtension == "sqlite" || $0.pathExtension == "sqlite-wal" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private nonisolated static func fingerprint(of file: URL) -> String {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(file.lastPathComponent) \(modified) \(values?.fileSize ?? 0)"
    }

    /// Reads the profile names from one store, or nil when it cannot be read. Works on a private copy: opening
    /// Firefox's own file would leave lock and log files in Firefox's folder, and could make a running Firefox wait.
    nonisolated static func readNames(fromStore store: URL) -> [String]? {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory
            .appendingPathComponent("desktabs-firefox-profiles-\(UUID().uuidString)", isDirectory: true)
        guard (try? fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? fileManager.removeItem(at: scratch) }

        let copy = scratch.appendingPathComponent(store.lastPathComponent)
        guard (try? fileManager.copyItem(at: store, to: copy)) != nil else { return nil }
        let log = URL(fileURLWithPath: store.path + "-wal")
        try? fileManager.copyItem(at: log, to: URL(fileURLWithPath: copy.path + "-wal"))

        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(copy.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "SELECT name FROM Profiles ORDER BY id", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        var names: [String] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) {
                names.append(String(cString: text))
            }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE ? names : nil
    }
}

import Foundation

/// Picks a display's entry in the window server's per-display desktop list (`CGSCopyManagedDisplaySpaces`).
public enum SpaceEntries {
    /// With "Displays have separate Spaces" turned off there is a single entry for every display.
    public static let sharedIdentifier = "Main"

    /// The entry whose identifier is the display's UUID; with separate Spaces off, the one shared entry.
    public static func index(forDisplay uuid: String, in identifiers: [String]) -> Int? {
        if let i = identifiers.firstIndex(where: { $0.caseInsensitiveCompare(uuid) == .orderedSame }) { return i }
        if identifiers.count == 1, identifiers[0].caseInsensitiveCompare(sharedIdentifier) == .orderedSame { return 0 }
        return nil
    }
}

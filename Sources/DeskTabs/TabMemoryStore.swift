import CryptoKit
import DeskTabsCore
import Foundation
import Security

/// Remembers every place's tab order and pins, between launches too.
@MainActor
final class TabMemoryStore {
    private static let defaultsKey = "tabOrder"
    private static let saveDelay: TimeInterval = 2

    private struct Saved: Codable {
        /// The login session the window numbers belong to.
        let session: String
        var places: [String: [TabRecord]]
    }

    private var memories: [DesktopPlace: TabMemory] = [:]
    /// Has none for a place macOS doesn't identify; its order then lasts until DeskTabs quits.
    private var storageKeys: [DesktopPlace: String] = [:]
    private var saved: [String: [TabRecord]]
    private var pendingSave: DispatchWorkItem?

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let stored = try? JSONDecoder().decode(Saved.self, from: data) else { saved = [:]; return }
        saved = stored.session == Self.session ? stored.places : stored.places.mapValues {
            var memory = TabMemory(records: $0)
            memory.forgetWindowIDs()
            return memory.records
        }
    }

    /// Every place seen since DeskTabs started.
    var places: Set<DesktopPlace> { Set(memories.keys) }

    /// Hashed, since titles can be private and only have to be compared.
    static func titleKey(_ title: String) -> String {
        title.isEmpty ? "" : SHA256.hash(data: Data(title.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The place's tabs, restored from the saved ones the first time it is seen.
    func memory(at place: DesktopPlace) -> TabMemory {
        if let known = memories[place] { return known }
        let memory = TabMemory(records: storageKey(of: place).flatMap { saved[$0] } ?? [])
        memories[place] = memory
        return memory
    }

    func update(at place: DesktopPlace, _ change: (inout TabMemory) -> Void) {
        var memory = memory(at: place)
        let before = memory
        change(&memory)
        guard memory != before else { return }
        memories[place] = memory
        guard let key = storageKey(of: place) else { return }
        saved[key] = memory.records
        saveSoon()
    }

    /// Writes changes now, since quitting leaves no later.
    func flush() {
        guard let pendingSave else { return }
        pendingSave.cancel()
        save()
    }

    /// Window titles can change many times a second, so changes are written together.
    private func saveSoon() {
        guard pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    private func save() {
        pendingSave = nil
        guard let data = try? JSONEncoder().encode(Saved(session: Self.session, places: saved)) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    private func storageKey(of place: DesktopPlace) -> String? {
        if let known = storageKeys[place] { return known }
        // Only the desktop that is showing can be identified.
        guard Spaces.current(on: place.display) == place.space, let key = Spaces.storageKey(on: place.display) else { return nil }
        storageKeys[place] = key
        return key
    }

    /// Changes when the user logs in again or the Mac restarts, as window numbers do.
    private static let session: String = {
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        var boot = [UInt8](repeating: 0, count: size)
        sysctlbyname("kern.bootsessionuuid", &boot, &size, nil, 0)
        var login = SecuritySessionId()
        var attributes = SessionAttributeBits()
        SessionGetInfo(callerSecuritySession, &login, &attributes)
        return "\(String(decoding: boot.prefix { $0 != 0 }, as: UTF8.self))/\(login)"
    }()
}

import Foundation

/// Tracks apps whose AXEnhancedUserInterface was temporarily suspended so crash recovery can turn it back on.
public struct EnhancedUISuspension<ID: Hashable> {
    private var looked: Set<ID> = []
    private var off: Set<ID> = []

    public init() {}

    public mutating func needsLook(_ id: ID) -> Bool { looked.insert(id).inserted }
    public mutating func turnedOff(_ id: ID) { off.insert(id) }
    public var isActive: Bool { !off.isEmpty }
    public var isIdle: Bool { looked.isEmpty }

    public mutating func end() -> Set<ID> {
        defer { looked = []; off = [] }
        return off
    }
}

extension EnhancedUISuspension: Sendable where ID: Sendable {}

public struct EnhancedUIRecord: Codable, Equatable, Sendable {
    public let bundle: String?
    public let pid: Int32
    public let launched: Double?

    public init(bundle: String?, pid: Int32, launched: Double?) {
        self.bundle = bundle
        self.pid = pid
        self.launched = launched
    }

    public func isSameProcess(as other: EnhancedUIRecord) -> Bool {
        guard bundle != nil || launched != nil, pid == other.pid, bundle == other.bundle else { return false }
        switch (launched, other.launched) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a - b) < 1
        default: return false
        }
    }

    public static func toRestore(_ recorded: [EnhancedUIRecord], running: [EnhancedUIRecord]) -> [Int32] {
        recorded.filter { r in running.contains { r.isSameProcess(as: $0) } }.map(\.pid)
    }

    public static func encode(_ records: [EnhancedUIRecord]) -> Data? { try? JSONEncoder().encode(records) }

    public static func decode(_ data: Data?) -> [EnhancedUIRecord] {
        data.flatMap { try? JSONDecoder().decode([EnhancedUIRecord].self, from: $0) } ?? []
    }
}

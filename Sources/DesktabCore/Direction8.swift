/// Cardinal directions in AX coordinates (up is dy = -1).
public enum Direction8: CaseIterable, Sendable {
    case left, right, up, down, upLeft, upRight, downLeft, downRight

    public var dx: Int {
        switch self {
        case .left, .upLeft, .downLeft: -1
        case .right, .upRight, .downRight: 1
        case .up, .down: 0
        }
    }

    public var dy: Int {
        switch self {
        case .up, .upLeft, .upRight: -1
        case .down, .downLeft, .downRight: 1
        case .left, .right: 0
        }
    }

    public var isCardinal: Bool { dx == 0 || dy == 0 }
}

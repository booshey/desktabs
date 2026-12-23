import CoreGraphics

/// A wrapped window that ends up on another display or desktop joins the tab group there instead of snapping back.
public enum WindowRehome {
    public enum Decision: Equatable, Sendable {
        /// Still belongs to its current group.
        case stay
        /// On another desktop: re-sync moves it to that desktop's group.
        case resync
        /// Mostly on another display: joins the showing desktop's group there.
        case join(display: UInt32)
    }

    /// `isParked` windows belong to a desktop that isn't showing, so where they sit says nothing about their group.
    public static func decide(frame: CGRect, space: UInt64?, groupSpace: UInt64, groupDisplay: UInt32,
                              arriving: Bool, isParked: Bool = false, displays: [Display]) -> Decision {
        guard !arriving, !isParked else { return .stay }
        if let space, space != groupSpace { return .resync }
        guard let other = display(holdingMostOf: frame, in: displays), other.id != groupDisplay else { return .stay }
        return .join(display: other.id)
    }

    /// The display holding more than half of `frame`'s area, if any.
    static func display(holdingMostOf frame: CGRect, in displays: [Display]) -> Display? {
        let area = frame.width * frame.height
        guard area > 0 else { return nil }
        return displays.first { d in
            let i = d.frame.intersection(frame)
            return !i.isNull && i.width * i.height > area / 2
        }
    }
}

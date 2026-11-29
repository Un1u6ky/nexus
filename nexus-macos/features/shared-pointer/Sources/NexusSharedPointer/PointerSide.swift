import Foundation

/// Where the other computer stands next to this screen. Automatic lets the pointer leave by either side,
/// as before; Left or Right lets it leave only by that side, so the other edge stays a plain screen edge.
public enum PointerSide: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case left
    case right

    public var id: String { rawValue }

    /// True when the pointer may cross to the other computer by the left edge (`leftEdge`) or the right one.
    public func allows(leftEdge: Bool) -> Bool {
        switch self {
        case .automatic: return true
        case .left: return leftEdge
        case .right: return !leftEdge
        }
    }

    /// The side as the other computer sees it: this one on its left is it on this one's right.
    public var mirrored: PointerSide {
        switch self {
        case .automatic: return .automatic
        case .left: return .right
        case .right: return .left
        }
    }
}

/// Where the other computer stands, with when the person chose it, so the two computers agree.
/// Each one sends its choice to the computer the pointer goes to in its presence message, even while the
/// shared pointer is off; the later choice wins on both, mirrored.
public struct PointerPlace: Equatable, Sendable {
    public var side: PointerSide
    /// When the person last chose, in seconds since 1970; 0 when nobody chose yet.
    public var stamp: UInt32

    public init(side: PointerSide, stamp: UInt32) {
        self.side = side
        self.stamp = stamp
    }

    /// The other computer keeps this one on `side`, chosen at `stamp`. A later choice than ours is taken, mirrored.
    public func heard(side: PointerSide, stamp: UInt32) -> PointerPlace? {
        guard stamp > self.stamp else { return nil }
        return PointerPlace(side: side.mirrored, stamp: stamp)
    }

    /// Now, as a stamp.
    public static func now() -> UInt32 {
        UInt32(clamping: Int(Date().timeIntervalSince1970))
    }
}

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
}

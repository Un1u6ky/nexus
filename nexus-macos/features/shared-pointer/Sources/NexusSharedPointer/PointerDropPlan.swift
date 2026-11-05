import Foundation

/// What the receiving computer does with files dragged in from another computer.
/// The pointer packets and the files travel on different channels, so either may come first.
public struct PointerDropPlan: Equatable {
    public enum Action: Equatable {
        /// Start a system drag with these files under the cursor.
        case start([String])
        /// The button came up over the target app: finish the drag there.
        case drop
        /// The pointer went back before the drop: end the drag without dropping.
        case cancel
        /// The button came up before the files arrived: keep them in the save folder.
        case save([String])
    }

    enum Phase: Equatable {
        case idle
        case held(UUID)
        case dragging(UUID)
        case releasedEarly(UUID)
    }

    /// Files that arrived before the pointer, and when, so a late pointer can still pick them up.
    struct Early: Equatable {
        var peer: UUID
        var paths: [String]
        var at: TimeInterval
    }

    static let earlyLimit: TimeInterval = 5

    var phase = Phase.idle
    var early: Early?

    public init() {}

    public var dragging: Bool {
        if case .dragging = phase { return true }
        return false
    }

    /// The pointer came in from peer with the left button held over dragged files.
    public mutating func held(by peer: UUID, now: TimeInterval) -> Action? {
        if let early, early.peer == peer, now - early.at <= Self.earlyLimit {
            self.early = nil
            phase = .dragging(peer)
            return .start(early.paths)
        }
        early = nil
        phase = .held(peer)
        return nil
    }

    /// The dragged files from peer are stored and can be handed to a drop.
    public mutating func ready(from peer: UUID, paths: [String], now: TimeInterval) -> Action? {
        guard !paths.isEmpty else { return nil }
        switch phase {
        case .held(peer):
            phase = .dragging(peer)
            return .start(paths)
        case .releasedEarly(peer):
            phase = .idle
            return .save(paths)
        case .idle:
            early = Early(peer: peer, paths: paths, at: now)
            return nil
        default:
            return nil
        }
    }

    /// The left button came up on peer's side.
    public mutating func released(by peer: UUID) -> Action? {
        switch phase {
        case .dragging(peer):
            phase = .idle
            return .drop
        case .held(peer):
            phase = .releasedEarly(peer)
            return nil
        default:
            return nil
        }
    }

    /// The pointer went back to peer.
    public mutating func left(to peer: UUID) -> Action? {
        switch phase {
        case .dragging(peer):
            phase = .idle
            return .cancel
        case .held(peer):
            phase = .idle
            return nil
        default:
            return nil
        }
    }
}

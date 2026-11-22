import Foundation

public enum TransferPhase: String, Codable, Equatable, Sendable {
    case idle
    case requested
    case waitingForAcceptance
    case accepted
    case transferring
    case verifying
    case completed
    case rejected
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .rejected, .failed, .cancelled:
            return true
        default:
            return false
        }
    }

    /// A transfer that moves bytes now. Nexus asks iOS for a little more time off screen while one runs; one that
    /// still waits for a tap on Accept does not need it.
    public var keepsAppAwake: Bool {
        switch self {
        case .requested, .accepted, .transferring, .verifying:
            return true
        default:
            return false
        }
    }
}

public enum TransferDirection: String, Codable, Sendable {
    case outgoing
    case incoming
}

public struct TransferSnapshot: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var peerName: String
    public var direction: TransferDirection
    public var fileName: String
    public var bytesDone: Int64
    public var bytesTotal: Int64
    public var phase: TransferPhase
    public var speedBytesPerSecond: Double
    public var etaSeconds: Double?
    public var statusText: String
    /// Where a received transfer was saved: the top-level files and folders.
    public var savedPaths: [String] = []

    public init(
        id: UUID,
        peerName: String,
        direction: TransferDirection,
        fileName: String,
        bytesDone: Int64,
        bytesTotal: Int64,
        phase: TransferPhase,
        speedBytesPerSecond: Double,
        etaSeconds: Double?,
        statusText: String
    ) {
        self.id = id
        self.peerName = peerName
        self.direction = direction
        self.fileName = fileName
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.phase = phase
        self.speedBytesPerSecond = speedBytesPerSecond
        self.etaSeconds = etaSeconds
        self.statusText = statusText
    }

    /// A finished incoming transfer can be shown in Files.
    public var canReveal: Bool {
        direction == .incoming && phase == .completed && !savedPaths.isEmpty
    }

    public var fraction: Double {
        guard bytesTotal > 0 else { return phase == .completed ? 1 : 0 }
        return min(1, Double(bytesDone) / Double(bytesTotal))
    }
}

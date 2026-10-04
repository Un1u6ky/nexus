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
}

public enum TransferEvent: Equatable, Sendable {
    case request
    case metadataReady
    case accept
    case reject
    case startBytes
    case bytesFinished
    case hashOk
    case hashFailed
    case cancel
    case fail
}

public struct TransferStateMachine: Equatable, Sendable {
    public private(set) var phase: TransferPhase

    public init(phase: TransferPhase = .idle) {
        self.phase = phase
    }

    public mutating func apply(_ event: TransferEvent) throws {
        phase = try Self.transition(from: phase, event: event)
    }

    public static func transition(from phase: TransferPhase, event: TransferEvent) throws -> TransferPhase {
        switch (phase, event) {
        case (.idle, .request):
            return .requested
        case (.requested, .metadataReady):
            return .waitingForAcceptance
        case (.waitingForAcceptance, .accept):
            return .accepted
        case (.waitingForAcceptance, .reject):
            return .rejected
        case (.accepted, .startBytes):
            return .transferring
        case (.transferring, .bytesFinished):
            return .verifying
        case (.verifying, .hashOk):
            return .completed
        case (.verifying, .hashFailed):
            return .failed
        case (.requested, .cancel), (.waitingForAcceptance, .cancel), (.accepted, .cancel), (.transferring, .cancel), (.verifying, .cancel):
            return .cancelled
        case (.idle, .fail), (.requested, .fail), (.waitingForAcceptance, .fail), (.accepted, .fail), (.transferring, .fail), (.verifying, .fail):
            return .failed
        default:
            throw NearbyError.invalidState("\(phase.rawValue) +\(event)")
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

    public var fraction: Double {
        guard bytesTotal > 0 else { return phase == .completed ? 1 : 0 }
        return min(1, Double(bytesDone) / Double(bytesTotal))
    }
}

struct SpeedEstimator {
    private var samples: [(Date, Int64)] = []

    mutating func mark(bytes: Int64, at date: Date = Date()) -> Double {
        samples.append((date, bytes))
        samples.removeAll { date.timeIntervalSince($0.0) > 3 }
        guard let first = samples.first, let last = samples.last else { return 0 }
        let dt = last.0.timeIntervalSince(first.0)
        guard dt > 0.05 else { return 0 }
        return Double(last.1 - first.1) / dt
    }
}

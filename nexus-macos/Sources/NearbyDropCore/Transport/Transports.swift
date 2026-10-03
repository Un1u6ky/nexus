import Foundation
import Network

protocol TransferLink: AnyObject, Sendable {
    func send(_ message: ProtocolMessage) async throws
    func receive(timeout: TimeInterval) async throws -> ProtocolMessage
    func close()
}

extension FrameChannel: TransferLink {}

public protocol NearbyTransport: AnyObject, Sendable {
    var kind: TransportKind { get }
    func connect() async throws
    func send(_ message: ProtocolMessage) async throws
    func receive() async throws -> ProtocolMessage
    func close()
}

final class LocalNetworkTransport: NearbyTransport, TransferLink, @unchecked Sendable {
    let kind: TransportKind = .localNetwork
    private let endpoint: NWEndpoint
    private let parameters: NWParameters
    private var channel: FrameChannel?
    private let queue = DispatchQueue(label: "nearbydrop.lan-transport")

    init(endpoint: NWEndpoint, parameters: NWParameters) {
        self.endpoint = endpoint
        self.parameters = parameters
    }

    func connect() async throws {
        let connection = NWConnection(to: endpoint, using: parameters)
        try await Self.waitUntilReady(connection, queue: queue)
        let channel = FrameChannel(connection: connection)
        channel.start()
        self.channel = channel
        ndLog(.transport, "LAN connection ready")
    }

    func send(_ message: ProtocolMessage) async throws {
        guard let channel else { throw NearbyError.closed }
        try await channel.send(message)
    }

    func receive() async throws -> ProtocolMessage {
        guard let channel else { throw NearbyError.closed }
        return try await channel.receive()
    }

    func receive(timeout: TimeInterval) async throws -> ProtocolMessage {
        guard let channel else { throw NearbyError.closed }
        return try await channel.receive(timeout: timeout)
    }

    func close() {
        channel?.close()
    }

    static func waitUntilReady(_ connection: NWConnection, queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ResumeOnce<Void>()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.resume(continuation, with: .success(()))
                case .failed(let error):
                    gate.resume(continuation, with: .failure(error))
                case .cancelled:
                    gate.resume(continuation, with: .failure(NearbyError.closed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}

public final class BluetoothTransport: NearbyTransport, @unchecked Sendable {
    public let kind: TransportKind = .bluetooth

    public init() {}

    public func connect() async throws {
        throw NearbyError.bluetoothTransferUnsupported
    }

    public func send(_ message: ProtocolMessage) async throws {
        throw NearbyError.bluetoothTransferUnsupported
    }

    public func receive() async throws -> ProtocolMessage {
        throw NearbyError.bluetoothTransferUnsupported
    }

    public func close() {}
}

final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func resume(_ continuation: CheckedContinuation<T, Error>, with result: Result<T, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return }
        resumed = true
        continuation.resume(with: result)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

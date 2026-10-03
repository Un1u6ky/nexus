import Foundation
import Network

final class FrameChannel: @unchecked Sendable {
    let connection: NWConnection
    private let lock = NSLock()
    private var reader = FrameReader()
    private var inbox: [ProtocolMessage] = []
    private var waiters: [CheckedContinuation<ProtocolMessage, Error>] = []
    private var started = false
    private var closed = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        lock.lock()
        if started || closed {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()
        pump()
    }

    func send(_ message: ProtocolMessage) async throws {
        let bytes = try FrameCodec.encode(message)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receive() async throws -> ProtocolMessage {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !inbox.isEmpty {
                let message = inbox.removeFirst()
                lock.unlock()
                continuation.resume(returning: message)
                return
            }
            if closed {
                lock.unlock()
                continuation.resume(throwing: NearbyError.closed)
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func receive(timeout: TimeInterval) async throws -> ProtocolMessage {
        try await withThrowingTaskGroup(of: ProtocolMessage.self) { group in
            group.addTask { try await self.receive() }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw NearbyError.timeout
            }
            do {
                guard let message = try await group.next() else {
                    throw NearbyError.timeout
                }
                group.cancelAll()
                return message
            } catch {
                group.cancelAll()
                close()
                throw error
            }
        }
    }

    func close() {
        fail(NearbyError.closed)
    }

    private func pump() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            self?.handle(data: data, isComplete: isComplete, error: error)
        }
    }

    private func handle(data: Data?, isComplete: Bool, error: NWError?) {
        lock.lock()
        let alreadyClosed = closed
        lock.unlock()
        if alreadyClosed { return }
        if let data, !data.isEmpty {
            do {
                let frames = try takeFrames(data)
                try deliver(frames)
            } catch {
                fail(error)
                return
            }
        }
        if let error {
            fail(error)
            return
        }
        if isComplete {
            fail(NearbyError.closed)
            return
        }
        pump()
    }

    private func takeFrames(_ data: Data) throws -> [Frame] {
        lock.lock()
        defer { lock.unlock() }
        return try reader.append(data)
    }

    private func deliver(_ frames: [Frame]) throws {
        var messages: [ProtocolMessage] = []
        for frame in frames {
            messages.append(try FrameCodec.decode(frame))
        }
        for message in messages {
            lock.lock()
            if waiters.isEmpty {
                inbox.append(message)
                lock.unlock()
            } else {
                let waiter = waiters.removeFirst()
                lock.unlock()
                waiter.resume(returning: message)
            }
        }
    }

    private func fail(_ error: Error) {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        connection.cancel()
        for waiter in pending {
            waiter.resume(throwing: error)
        }
    }
}

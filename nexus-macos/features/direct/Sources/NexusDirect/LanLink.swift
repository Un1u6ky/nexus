import Foundation
import Network

final class LanLink {
    var onDone: (() -> Void)?
    /// The bytes of a transfer pass through here. Off the main queue: off screen iOS runs the main thread of a
    /// background app slowly, and a file crawled while Nexus was away.
    private static let queue = DispatchQueue(label: "nexus.lan.bridge", qos: .userInitiated)

    private let incoming: NWConnection
    private let outgoing: NWConnection
    private var closed = false
    private var pumping = false

    init(incoming: NWConnection, outgoing: NWConnection) {
        self.incoming = incoming
        self.outgoing = outgoing
    }

    func start() {
        incoming.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
        }
        outgoing.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.pump()
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        // A vanished peer can leave a Network.framework connection waiting indefinitely.
        Self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            if let self, !self.pumping { self.close() }
        }
        incoming.start(queue: Self.queue)
        outgoing.start(queue: Self.queue)
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        read(from: incoming, to: outgoing)
        read(from: outgoing, to: incoming)
    }

    private func read(from source: NWConnection, to sink: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                sink.send(content: data, completion: .contentProcessed { [weak self] sendError in
                    guard let self, !self.closed else { return }
                    if sendError != nil || isComplete || error != nil {
                        self.close()
                    } else {
                        self.read(from: source, to: sink)
                    }
                })
                return
            }
            if isComplete || error != nil {
                self.close()
            } else {
                self.read(from: source, to: sink)
            }
        }
    }

    func stop() {
        Self.queue.async { [self] in
            close()
        }
    }

    private func close() {
        guard !closed else { return }
        closed = true
        incoming.cancel()
        outgoing.cancel()
        onDone?()
    }
}

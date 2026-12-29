import Darwin
import Foundation

/// A trusted computer offering an existing screen or a virtual display.
struct DisplayPeer: Identifiable, Equatable {
    var id: UUID
    var name: String
    var host: String
    var port: UInt16
    var virtual: Bool = true
}

/// The probe and its answer, kept apart so the tests can read them. The same bytes as on the Mac.
enum DesktopProbeMessage {
    static let port: UInt16 = 47623

    /// The probe payload: the viewer's rotating id as 36 characters, then 65 zero bytes where a key once went.
    static func request(id: UUID) -> Data {
        Data(id.uuidString.utf8) + Data(count: 65)
    }

    /// The answer payload: the host's rotating id as 36 characters, then its mode, empty or "display".
    static func answer(_ payload: Data) -> (id: UUID, mode: String)? {
        guard payload.count >= 36, payload.count <= 64,
              let text = String(data: payload.prefix(36), encoding: .utf8),
              let id = UUID(uuidString: text),
              let mode = String(data: payload.dropFirst(36), encoding: .utf8) else { return nil }
        return (id, mode)
    }
}

/// Probes the trusted computers at the file session addresses. A virtual monitor answers with "display";
/// a host sharing its existing screen answers with an empty mode.
final class DisplayProbe {
    /// An answer older than this no longer lists the computer.
    static let lifetime: TimeInterval = 10

    var onPeers: (([DisplayPeer]) -> Void)?
    /// Turns the rotating id in an answer into the trusted computer's id.
    var resolve: ((UUID) -> UUID)?
    private let lock = NSLock()
    private var socket: DesktopSocket?
    private var expected: [String: UUID] = [:]
    private var seen: [UUID: (peer: DisplayPeer, at: Date)] = [:]
    private var running = false

    /// Sends one probe to every address of every target. The socket opens on the first call.
    func send(_ targets: [(id: UUID, host: String)], localID: UUID, directPorts: [UUID: UInt16]) {
        let targets = targets.compactMap { target -> (id: UUID, host: String, port: UInt16)? in
            if target.host != "127.0.0.1" { return (target.id, target.host, DesktopProbeMessage.port) }
            guard let port = directPorts[target.id] else { return nil }
            return (target.id, target.host, port)
        }
        lock.lock()
        expected = Dictionary(targets.map { ("\($0.host):\($0.port)", $0.id) }, uniquingKeysWith: { first, _ in first })
        let wanted = Set(targets.map(\.id))
        seen = seen.filter { wanted.contains($0.key) && Date().timeIntervalSince($0.value.at) < Self.lifetime }
        lock.unlock()
        publish()
        guard !targets.isEmpty, let socket = open() else { return }
        let packet = DesktopPacket(kind: .probe, payload: DesktopProbeMessage.request(id: localID))
        for target in targets {
            if let address = DesktopSocket.address(host: target.host, port: target.port) {
                socket.send(packet, to: address)
            }
        }
    }

    func stop() {
        lock.lock()
        running = false
        let current = socket
        socket = nil
        seen.removeAll()
        lock.unlock()
        current?.close()
        publish()
    }

    private func open() -> DesktopSocket? {
        lock.lock()
        defer { lock.unlock() }
        if let socket { return socket }
        guard let made = try? DesktopSocket(), (try? made.bind()) != nil else { return nil }
        socket = made
        running = true
        let thread = Thread { [weak self] in
            while let self, self.isRunning(made) {
                guard let (packet, address) = made.receive() else { continue }
                self.receive(packet, from: address)
            }
        }
        thread.name = "nexus-display-probe"
        thread.start()
        return made
    }

    private func isRunning(_ socket: DesktopSocket) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && self.socket === socket
    }

    private func receive(_ packet: DesktopPacket, from address: sockaddr_in) {
        guard packet.kind == .present, let answer = DesktopProbeMessage.answer(packet.payload) else { return }
        let id = resolve?(answer.id) ?? answer.id
        let host = DesktopSocket.host(address)
        lock.lock()
        // Only the computer that was asked at this address may answer for it.
        let port = UInt16(bigEndian: address.sin_port)
        guard expected["\(host):\(port)"] == id else {
            lock.unlock()
            return
        }
        if answer.mode == "display" || answer.mode.isEmpty {
            seen[id] = (DisplayPeer(id: id, name: "", host: host, port: port, virtual: answer.mode == "display"), Date())
        } else {
            seen[id] = nil
        }
        lock.unlock()
        publish()
    }

    private func publish() {
        lock.lock()
        let now = Date()
        let found = seen.values.filter { now.timeIntervalSince($0.at) < Self.lifetime }.map(\.peer)
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onPeers?(found) }
    }
}

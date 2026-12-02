import Darwin
import Foundation

/// A computer that offers itself as a display: it pressed Add Display and answered the probe.
struct DisplayPeer: Identifiable, Equatable {
    var id: UUID
    var name: String
    var host: String
    var port: UInt16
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

/// Finds the computers that offer a display. The phone asks every trusted computer at the addresses the file
/// session knows, so it needs no mDNS of its own and works over a mesh network such as Tailscale too. Only a
/// computer that pressed Add Display answers with the mode "display"; one that shares its screen is not listed.
final class DisplayProbe {
    /// An answer older than this no longer lists the computer.
    static let lifetime: TimeInterval = 10

    var onPeers: (([UUID: String]) -> Void)?
    /// Turns the rotating id in an answer into the trusted computer's id.
    var resolve: ((UUID) -> UUID)?
    private let lock = NSLock()
    private var socket: DesktopSocket?
    private var expected: [String: UUID] = [:]
    private var seen: [UUID: (host: String, at: Date)] = [:]
    private var running = false

    /// Sends one probe to every address of every target. The socket opens on the first call.
    func send(_ targets: [(id: UUID, host: String)], localID: UUID) {
        lock.lock()
        expected = Dictionary(targets.map { ($0.host, $0.id) }, uniquingKeysWith: { first, _ in first })
        let wanted = Set(targets.map(\.id))
        seen = seen.filter { wanted.contains($0.key) && Date().timeIntervalSince($0.value.at) < Self.lifetime }
        lock.unlock()
        publish()
        guard !targets.isEmpty, let socket = open() else { return }
        let packet = DesktopPacket(kind: .probe, payload: DesktopProbeMessage.request(id: localID))
        for target in targets {
            if let address = DesktopSocket.address(host: target.host, port: DesktopProbeMessage.port) {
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
        guard expected[host] == id else {
            lock.unlock()
            return
        }
        if answer.mode == "display" {
            seen[id] = (host, Date())
        } else {
            seen[id] = nil
        }
        lock.unlock()
        publish()
    }

    private func publish() {
        lock.lock()
        let now = Date()
        var found: [UUID: String] = [:]
        for (id, entry) in seen where now.timeIntervalSince(entry.at) < Self.lifetime {
            found[id] = entry.host
        }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onPeers?(found) }
    }
}

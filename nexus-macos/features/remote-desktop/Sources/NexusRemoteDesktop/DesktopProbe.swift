import Darwin
import Foundation

/// Finds a sharing computer at the address the file session already knows.
/// mDNS does not cross a mesh network such as Tailscale, so the viewer asks each trusted computer directly.
final class DesktopProbe {
    /// An answer older than this no longer lists the computer.
    static let lifetime: TimeInterval = 15

    var onPeers: (([DesktopPeer]) -> Void)?
    /// Turns the rotating id in an answer into the trusted computer's id.
    var resolve: ((UUID) -> UUID)?
    private let lock = NSLock()
    private var socket: DesktopSocket?
    private var expected: [String: UUID] = [:]
    private var seen: [UUID: (peer: DesktopPeer, at: Date)] = [:]
    private var running = false

    /// Sends one probe to every address of every target. The socket opens on the first call.
    /// `localID` is this computer's rotating id and `publicKey` 65 zero bytes: a probe that reaches a stranger
    /// at an old address names nothing.
    func send(_ targets: [(id: UUID, host: String, port: UInt16)], localID: UUID, publicKey: Data) {
        guard publicKey.count == 65 else { return }
        lock.lock()
        expected = Dictionary(targets.map { ("\($0.host):\($0.port)", $0.id) }, uniquingKeysWith: { first, _ in first })
        let wanted = Set(targets.map(\.id))
        seen = seen.filter { wanted.contains($0.key) && Date().timeIntervalSince($0.value.at) < Self.lifetime }
        lock.unlock()
        publish()
        guard !targets.isEmpty, let socket = open() else { return }
        let packet = DesktopPacket(kind: .probe, payload: DesktopProbeMessage.request(id: localID, publicKey: publicKey))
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
        thread.name = "nexus-desktop-probe"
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
        seen[id] = (DesktopPeer(id: id, name: "", host: host, port: port, mode: answer.mode), Date())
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

/// The probe and its answer, kept apart so the tests can read them.
public enum DesktopProbeMessage {
    /// The probe payload: the viewer's id as 36 characters, then its 65-byte public key, as in a hello.
    public static func request(id: UUID, publicKey: Data) -> Data {
        Data(id.uuidString.utf8) + publicKey
    }

    /// The answer payload: the host's id as 36 characters, then its mode, empty or "display".
    public static func reply(id: UUID, mode: String) -> Data {
        Data(id.uuidString.utf8) + Data(mode.utf8)
    }

    public static func answer(_ payload: Data) -> (id: UUID, mode: String)? {
        guard payload.count >= 36, payload.count <= 64,
              let text = String(data: payload.prefix(36), encoding: .utf8),
              let id = UUID(uuidString: text),
              let mode = String(data: payload.dropFirst(36), encoding: .utf8) else { return nil }
        return (id, mode)
    }

    /// Each IPv4 address the file session knows for a trusted computer that is online.
    public static func targets(_ computers: [DesktopComputer]) -> [(id: UUID, host: String, port: UInt16)] {
        computers.filter { $0.online && !$0.phone }.flatMap { computer in
            computer.host.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter(DesktopTarget.ipv4)
                .filter { $0 != "127.0.0.1" || computer.directPort != nil }
                .map { (id: computer.id, host: $0, port: $0 == "127.0.0.1" ? computer.directPort ?? DesktopTarget.port : DesktopTarget.port) }
        }
    }

    /// mDNS answers first; a probe answer fills in a computer mDNS did not reach.
    public static func merge(discovered: [DesktopPeer], probed: [DesktopPeer]) -> [DesktopPeer] {
        let known = Set(discovered.map(\.id))
        return discovered + probed.filter { !known.contains($0.id) }
    }
}

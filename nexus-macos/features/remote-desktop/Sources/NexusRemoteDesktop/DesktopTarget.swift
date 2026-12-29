import Foundation

public struct DesktopComputer: Equatable {
    public var id: UUID
    public var name: String
    public var host: String
    public var online: Bool
    public var phone: Bool
    public var tablet: Bool
    public var directPort: UInt16?

    public init(id: UUID, name: String, host: String, online: Bool, phone: Bool, tablet: Bool = false, directPort: UInt16? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.online = online
        self.phone = phone
        self.tablet = tablet
        self.directPort = directPort
    }
}

public enum DesktopTarget {
    public static let port: UInt16 = 47623

    static func admitsWithoutPrompt(known: Bool, mobile: Bool, tablet: Bool, virtual: Bool) -> Bool {
        if virtual { return known || mobile }
        return tablet || (!mobile && known)
    }

    /// The file session already ranks a local address ahead of a mesh address.
    /// mDNS is only the fallback when that session has not named a host yet.
    public static func choose(sessionHost: String, mdnsHost: String, online: Bool, computer: Bool) -> String? {
        guard online, computer else { return nil }
        if let host = preferred(sessionHost) { return host }
        return preferred(mdnsHost)
    }

    static func preferred(_ text: String) -> String? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let lan = parts.first(where: { ipv4($0) && !mesh($0) }) { return lan }
        return parts.first(where: ipv4)
    }

    static func ipv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".")
        guard octets.count == 4 else { return false }
        return octets.allSatisfy { octet in
            guard let value = UInt8(octet) else { return false }
            return String(value) == octet
        }
    }

    static func mesh(_ host: String) -> Bool {
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4, octets[0] == 100 else { return false }
        return (64...127).contains(Int(octets[1]))
    }

    /// A computer is listed only while it is advertising the screen and is already trusted. The paired list supplies the name.
    public static func visible(discovered: [DesktopPeer], computers: [DesktopComputer]) -> [DesktopPeer] {
        discovered.compactMap { peer in
            guard let computer = computers.first(where: { $0.id == peer.id }), !computer.phone else { return nil }
            let name = computer.name.isEmpty ? peer.name : computer.name
            if computer.host == "127.0.0.1" {
                guard let port = computer.directPort else { return nil }
                return DesktopPeer(id: peer.id, name: name, host: computer.host, port: port, mode: peer.mode)
            }
            guard peer.host != "127.0.0.1" else { return nil }
            let host = computer.online
                ? (choose(sessionHost: computer.host, mdnsHost: peer.host, online: true, computer: true) ?? peer.host)
                : peer.host
            return DesktopPeer(id: peer.id, name: name, host: host, port: peer.port == 0 ? port : peer.port, mode: peer.mode)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

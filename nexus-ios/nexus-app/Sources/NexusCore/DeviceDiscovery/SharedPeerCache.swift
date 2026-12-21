import Foundation

/// Last LAN endpoints of devices confirmed in the main app. The Share extension
/// may be running before its own Bonjour browser has produced any results.
struct SharedPeer: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let platform: String
    let host: String
    let port: UInt16
    let capabilities: [String]
}

enum SharedPeerCache {
    static func recipients(cached: [SharedPeer], live: [SharedPeer], trusted: Set<UUID>, capability: String) -> [SharedPeer] {
        var byID: [UUID: SharedPeer] = [:]
        for peer in cached where trusted.contains(peer.id) {
            byID[peer.id] = peer
        }
        for peer in live where trusted.contains(peer.id) {
            let previous = byID[peer.id]
            byID[peer.id] = SharedPeer(id: peer.id, name: peer.name, platform: peer.platform,
                                       host: peer.host, port: peer.port,
                                       capabilities: peer.capabilities.isEmpty ? (previous?.capabilities ?? []) : peer.capabilities)
        }
        return byID.values.filter {
            !$0.host.isEmpty && $0.port != 0 && ($0.capabilities.isEmpty || $0.capabilities.contains(capability))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func file(in container: URL) -> URL {
        container.appendingPathComponent("SharePeers.json")
    }

    static func load(in container: URL) -> [SharedPeer] {
        guard let data = try? Data(contentsOf: file(in: container)),
              let peers = try? JSONDecoder().decode([SharedPeer].self, from: data) else { return [] }
        return peers
    }

    static func save(_ peers: [SharedPeer], in container: URL) throws {
        let previous = load(in: container)
        guard previous != peers else { return }
        try JSONEncoder().encode(peers).write(to: file(in: container), options: .atomic)
    }
}

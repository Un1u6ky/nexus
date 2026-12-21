import Foundation
import Network
#if os(macOS)
import NexusFFI
#endif

/// Main-queue discovery. Only the rotating presence identifier goes into Bonjour.
/// Rust connects through a loopback listener per peer and still authenticates TLS itself.
public final class AppleDirect {
    private static let type = "_nxs-direct._tcp"
    private let core: NexusClient
    private var approved: Set<UUID> = []
    private var advertised: UUID?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var routes: [UUID: (endpoint: NWEndpoint, listener: NWListener)] = [:]
    private var links: [ObjectIdentifier: LanLink] = [:]

    public init(core: NexusClient) { self.core = core }

    public static func eligible(_ device: NexusDevice) -> Bool {
        device.online && device.bluetooth && device.trust == .trusted &&
            (device.platform == "ios" || device.platform == "macos") &&
            (!device.lan || device.host == "127.0.0.1")
    }

    private static func parameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        return parameters
    }

    public func allow(_ id: UUID) { approved.insert(id) }

    public func update(_ devices: [NexusDevice]) {
        let candidates = devices.filter { approved.contains($0.id) && Self.eligible($0) }
        guard !candidates.isEmpty, let own = core.presenceID(),
              let port = NWEndpoint.Port(rawValue: core.listeningPort) else {
            stopDiscovery()
            return
        }
        if advertised != own {
            listener?.cancel()
            listener = nil
            advertised = own
        }
        if listener == nil, let server = try? NWListener(using: Self.parameters()) {
            listener = server
            server.service = .init(name: own.uuidString, type: Self.type)
            server.stateUpdateHandler = { [weak self, weak server] state in
                if case .failed = state, self?.listener === server { self?.listener = nil }
            }
            server.newConnectionHandler = { [weak self, weak server] incoming in
                guard let self, self.listener === server, self.listener != nil else { incoming.cancel(); return }
                self.forward(incoming, to: NWConnection(host: "127.0.0.1", port: port, using: .tcp))
            }
            server.start(queue: .main)
        }
        if browser == nil {
            let search = NWBrowser(for: .bonjour(type: Self.type, domain: nil), using: Self.parameters())
            browser = search
            search.stateUpdateHandler = { [weak self, weak search] state in
                if case .failed = state, self?.browser === search { self?.browser = nil }
            }
            search.start(queue: .main)
        }
        var live = Set<UUID>()
        for result in browser?.browseResults ?? [] {
            guard case let .service(name, _, _, _) = result.endpoint,
                  let seen = UUID(uuidString: name), seen != own else { continue }
            let id = core.resolvePresence(seen)
            guard let peer = candidates.first(where: { $0.id == id }), live.insert(id).inserted else { continue }
            if routes[id]?.endpoint != result.endpoint {
                routes.removeValue(forKey: id)?.listener.cancel()
                openRoute(id, to: result.endpoint)
            }
            guard let local = routes[id]?.listener.port?.rawValue else { continue }
            try? core.noteNearbyAt(id: seen, name: peer.name, platform: peer.platform,
                                   fingerprint: peer.fingerprint, hosts: "127.0.0.1", listenPort: local, source: .lan)
        }
        for id in routes.keys where !live.contains(id) { routes.removeValue(forKey: id)?.listener.cancel() }
    }

    public func owns(_ device: NexusDevice) -> Bool {
        device.host == "127.0.0.1" && routes[device.id]?.listener.port?.rawValue == device.port
    }

    private func openRoute(_ id: UUID, to endpoint: NWEndpoint) {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let local = try? NWListener(using: options) else { return }
        routes[id] = (endpoint, local)
        local.stateUpdateHandler = { [weak self, weak local] state in
            if case .failed = state, self?.routes[id]?.listener === local { self?.routes[id] = nil }
        }
        local.newConnectionHandler = { [weak self, weak local] incoming in
            guard let self, let local, self.routes[id]?.listener === local else { incoming.cancel(); return }
            self.forward(incoming, to: NWConnection(to: endpoint, using: Self.parameters()))
        }
        local.start(queue: .main)
    }

    private func forward(_ incoming: NWConnection, to outgoing: NWConnection) {
        guard links.count < 32 else { incoming.cancel(); outgoing.cancel(); return }
        let link = LanLink(incoming: incoming, outgoing: outgoing)
        let key = ObjectIdentifier(link)
        links[key] = link
        link.onDone = { [weak self] in DispatchQueue.main.async { self?.links[key] = nil } }
        link.start()
    }

    // A switch back to LAN or a rotating identifier must not interrupt a transfer.
    private func stopDiscovery() {
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
        for route in routes.values { route.listener.cancel() }
        routes.removeAll()
    }

    public func stop() {
        approved.removeAll()
        stopDiscovery()
        for link in links.values { link.stop() }
        links.removeAll()
    }
}

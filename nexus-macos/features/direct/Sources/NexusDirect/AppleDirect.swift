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
    private let directOnly: Bool
    private var approved: Set<UUID> = []
    private var advertised: UUID?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var routes: [UUID: (endpoint: NWEndpoint, listener: NWListener)] = [:]
    private var links: [ObjectIdentifier: LanLink] = [:]
    private let desktop: DirectDesktop

    public func desktopPort(_ peer: UUID) -> UInt16? { desktop.port(peer) }

    public init(core: NexusClient, directOnly: Bool = false) {
        self.core = core
        self.directOnly = directOnly
        self.desktop = DirectDesktop(directOnly: directOnly)
    }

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
        desktop.update(own: own, peers: candidates, resolve: core.resolvePresence)
        if listener == nil, let server = try? NWListener(using: Self.parameters()) {
            listener = server
            server.service = .init(name: own.uuidString, type: Self.type)
            server.stateUpdateHandler = { [weak self, weak server] state in
                if case .failed = state, self?.listener === server { self?.listener = nil }
            }
            server.newConnectionHandler = { [weak self, weak server] incoming in
                guard let self, self.listener === server, self.listener != nil else { incoming.cancel(); return }
                guard !self.directOnly || incoming.endpoint.interface?.name == "awdl0" else { incoming.cancel(); return }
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
            guard case let .service(name, _, domain, _) = result.endpoint,
                  let seen = UUID(uuidString: name), seen != own else { continue }
            let interface = result.interfaces.first { $0.name == "awdl0" }
            if directOnly && interface == nil { continue }
            let endpoint = directOnly
                ? NWEndpoint.service(name: name, type: Self.type, domain: domain, interface: interface)
                : result.endpoint
            let id = core.resolvePresence(seen)
            guard let peer = candidates.first(where: { $0.id == id }), live.insert(id).inserted else { continue }
            if routes[id]?.endpoint != endpoint {
                routes.removeValue(forKey: id)?.listener.cancel()
                openRoute(id, to: endpoint)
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
        desktop.stopDiscovery()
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
        desktop.stop()
        for link in links.values { link.stop() }
        links.removeAll()
    }
}

/// One loopback port per trusted computer. A separate service lets Network.framework
/// resolve the P2P interface without exposing link-local addresses to IPv4 viewers.
private final class DirectDesktop {
    private let type = "_nxs-rd._udp"
    private var service: NWListener?
    private var name: UUID?
    private var browser: NWBrowser?
    private var routes: [UUID: (endpoint: NWEndpoint, listener: NWListener)] = [:]
    private var flows: [ObjectIdentifier: DesktopFlow] = [:]
    private let directOnly: Bool

    init(directOnly: Bool) { self.directOnly = directOnly }

    func port(_ id: UUID) -> UInt16? { routes[id]?.listener.port?.rawValue }

    private func parameters() -> NWParameters {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        return parameters
    }

    func update(own: UUID, peers: [NexusDevice], resolve: @escaping (UUID) -> UUID) {
        let computers = Set(peers.filter { $0.platform == "macos" }.map(\.id))
        #if os(macOS)
        let allowed = Set(peers.map(\.id))
        admission = { seen in allowed.contains(resolve(seen)) }
        if name != own { service?.cancel(); service = nil; name = own }
        if service == nil, let server = try? NWListener(using: parameters()) {
            service = server
            server.service = .init(name: own.uuidString, type: type)
            server.stateUpdateHandler = { [weak self, weak server] state in
                if case .failed = state, self?.service === server { self?.service = nil }
            }
            server.newConnectionHandler = { [weak self, weak server] incoming in
                guard let self, let server, self.service === server else { incoming.cancel(); return }
                guard !self.directOnly || incoming.endpoint.interface?.name == "awdl0" else { incoming.cancel(); return }
                self.forward(incoming, to: NWConnection(host: "127.0.0.1", port: 47623, using: .udp),
                             admission: self.admission)
            }
            server.start(queue: .main)
        }
        #endif
        if computers.isEmpty { browser?.cancel(); browser = nil }
        else if browser == nil {
            let search = NWBrowser(for: .bonjour(type: type, domain: nil), using: parameters())
            browser = search
            search.stateUpdateHandler = { [weak self, weak search] state in
                if case .failed = state, self?.browser === search { self?.browser = nil }
            }
            search.start(queue: .main)
        }
        var live = Set<UUID>()
        for result in browser?.browseResults ?? [] {
            guard case let .service(text, _, domain, _) = result.endpoint,
                  let seen = UUID(uuidString: text), seen != own else { continue }
            let interface = result.interfaces.first { $0.name == "awdl0" }
            if directOnly && interface == nil { continue }
            let endpoint = directOnly ? NWEndpoint.service(name: text, type: type, domain: domain, interface: interface) : result.endpoint
            let id = resolve(seen)
            guard computers.contains(id), live.insert(id).inserted, routes[id]?.endpoint != endpoint else { continue }
            routes.removeValue(forKey: id)?.listener.cancel()
            let options = NWParameters.udp
            options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            guard let local = try? NWListener(using: options) else { continue }
            routes[id] = (endpoint, local)
            local.stateUpdateHandler = { [weak self, weak local] state in
                if case .failed = state, self?.routes[id]?.listener === local { self?.routes[id] = nil }
            }
            local.newConnectionHandler = { [weak self, weak local] incoming in
                guard let self, let local, self.routes[id]?.listener === local else { incoming.cancel(); return }
                self.forward(incoming, to: NWConnection(to: endpoint, using: self.parameters()))
            }
            local.start(queue: .main)
        }
        for id in routes.keys where !live.contains(id) { routes.removeValue(forKey: id)?.listener.cancel() }
    }

    private var admission: ((UUID) -> Bool)?

    private func forward(_ incoming: NWConnection, to outgoing: NWConnection, admission: ((UUID) -> Bool)? = nil) {
        guard flows.count < 32 else { incoming.cancel(); outgoing.cancel(); return }
        let key = ObjectIdentifier(incoming)
        let flow = DesktopFlow(incoming, outgoing, admission: admission) { [weak self] in self?.flows[key] = nil }
        flows[key] = flow
        flow.start()
    }

    func stopDiscovery() {
        admission = nil
        service?.cancel()
        service = nil
        browser?.cancel()
        browser = nil
        for route in routes.values { route.listener.cancel() }
        routes.removeAll()
    }

    func stop() {
        for flow in flows.values { flow.stop() }
        flows.removeAll()
    }
}

/// Preserve one datagram per message and one return path per source socket.
/// Only NXRD v2 reaches the fixed screen port. The screen still authenticates
/// its own handshake and packets. No arbitrary destination or TCP framing.
private final class DesktopFlow {
    private static let queue = DispatchQueue(label: "Nexus.Direct.NXRD", qos: .userInteractive)
    private let a: NWConnection
    private let b: NWConnection
    private var admission: ((UUID) -> Bool)?
    private var done: (() -> Void)?
    private var lastPacket = ProcessInfo.processInfo.systemUptime

    init(_ a: NWConnection, _ b: NWConnection, admission: ((UUID) -> Bool)?, done: @escaping () -> Void) {
        self.a = a
        self.b = b
        self.admission = admission
        self.done = done
    }

    func start() {
        for connection in [a, b] {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
            connection.start(queue: Self.queue)
        }
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.pump(self.a, self.b)
            self.pump(self.b, self.a)
            self.checkIdle()
        }
    }

    private func pump(_ source: NWConnection, _ sink: NWConnection) {
        source.receiveMessage { [weak self] data, _, complete, error in
            guard let self, self.done != nil else { return }
            guard error == nil, complete, let data, (28...1200).contains(data.count),
                  data.starts(with: [78, 88, 82, 68, 2]) else { self.close(); return }
            if source === self.a, let admit = self.admission {
                // A new remote flow starts with a probe or hello. Its rotating
                // identifier must resolve to a peer approved for this bridge.
                guard data.count >= 64, data[5] == 14 || data[5] == 6,
                      let text = String(data: data.dropFirst(28).prefix(36), encoding: .ascii),
                      let seen = UUID(uuidString: text), admit(seen) else { self.close(); return }
                self.admission = nil
            }
            self.lastPacket = ProcessInfo.processInfo.systemUptime
            sink.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self, self.done != nil else { return }
                if error != nil { self.close() } else { self.pump(source, sink) }
            })
        }
    }

    private func checkIdle() {
        Self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.done != nil else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastPacket >= 15 { self.close() }
            else { self.checkIdle() }
        }
    }

    func stop() { Self.queue.async { self.close() } }

    private func close() {
        guard let done else { return }
        self.done = nil
        a.cancel()
        b.cancel()
        DispatchQueue.main.async { done() }
    }
}

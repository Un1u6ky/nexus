import Foundation
import Network

final class LANDiscovery: @unchecked Sendable {
    var onUpdate: (([DiscoveredPeer]) -> Void)?

    private let identity: DeviceIdentity
    private let queue = DispatchQueue(label: "nearbydrop.lan")
    private var browser: NWBrowser?
    private var listener: NWListener?
    private let lock = NSLock()
    private var peers: [UUID: DiscoveredPeer] = [:]
    private var resolvedHosts: [UUID: String] = [:]

    init(identity: DeviceIdentity) {
        self.identity = identity
    }

    func start(listener: NWListener) {
        self.listener = listener
        publish()
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: ProtocolConstants.serviceType, domain: nil),
            using: parameters
        )
        browser.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                ndLog(.error, "Browser failed: \(error)")
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.ingest(results)
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    func publish() {
        guard let listener else { return }
        guard let port = listener.port?.rawValue, port != 0 else { return }
        var record = NWTXTRecord()
        record["id"] = identity.deviceId.uuidString.lowercased()
        record["name"] = truncateUTF8(identity.deviceName, maxBytes: 40)
        record["ver"] = "1"
        record["os"] = identity.platform.rawValue
        record["caps"] = identity.capabilities.map(\.rawValue).joined(separator: ",")
        record["pk"] = identity.publicKeyX963.base64EncodedString()
        record["fp"] = Hex.encode(identity.publicKeyFingerprint)
        record["port"] = String(port)
        listener.service = NWListener.Service(
            name: truncateUTF8(identity.deviceName, maxBytes: 63),
            type: ProtocolConstants.serviceType,
            domain: nil,
            txtRecord: record
        )
    }

    private func ingest(_ results: Set<NWBrowser.Result>) {
        var next: [UUID: DiscoveredPeer] = [:]
        for result in results {
            guard case let .service(name, type, domain, _) = result.endpoint else { continue }
            guard case let .bonjour(txt) = result.metadata else { continue }
            guard let idString = txt["id"], let deviceId = UUID(uuidString: idString) else { continue }
            guard deviceId != identity.deviceId else { continue }
            guard let version = Int(txt["ver"] ?? ""), version == Int(ProtocolConstants.version) else { continue }
            guard let platform = DevicePlatform(rawValue: txt["os"] ?? "") else { continue }
            guard let pk = txt["pk"], let publicKey = Data(base64Encoded: pk), publicKey.count == 65 else { continue }
            let capabilities = (txt["caps"] ?? "")
                .split(separator: ",")
                .map { Capability(rawValue: String($0)) }
            let port = UInt16(txt["port"] ?? "")
            let service = LANService(
                name: name,
                type: type,
                domain: domain,
                host: resolvedHosts[deviceId],
                port: port
            )
            let peer = DiscoveredPeer(
                deviceId: deviceId,
                deviceName: txt["name"] ?? name,
                platform: platform,
                protocolVersion: version,
                publicKeyX963: publicKey,
                capabilities: capabilities,
                transports: [.localNetwork],
                lanService: service,
                rssi: nil,
                lastSeen: Date()
            )
            next[deviceId] = peer
            if resolvedHosts[deviceId] == nil {
                resolve(peer, endpoint: result.endpoint)
            }
        }
        lock.lock()
        peers = next
        lock.unlock()
        onUpdate?(Array(next.values))
    }

    private func resolve(_ peer: DiscoveredPeer, endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                var host: String?
                var port = peer.lanService?.port
                if let remote = connection.currentPath?.remoteEndpoint, case let .hostPort(resolvedHost, resolvedPort) = remote {
                    host = "\(resolvedHost)"
                    port = resolvedPort.rawValue
                }
                connection.cancel()
                self.updateEndpoint(deviceId: peer.deviceId, host: host, port: port)
                if let host, let port {
                    ndLog(.discovery, "Resolved \(peer.deviceName) at \(host):\(port)", verbose: true)
                }
            case .failed, .cancelled:
                break
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func updateEndpoint(deviceId: UUID, host: String?, port: UInt16?) {
        lock.lock()
        guard var peer = peers[deviceId], var service = peer.lanService else {
            lock.unlock()
            return
        }
        if let host {
            resolvedHosts[deviceId] = host
        }
        service.host = host ?? service.host
        service.port = port ?? service.port
        peer.lanService = service
        peers[deviceId] = peer
        let snapshot = Array(peers.values)
        lock.unlock()
        onUpdate?(snapshot)
    }
}

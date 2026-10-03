import Foundation
import Network

/// NX01 session kept for the existing protocol tests.
/// The app and `nearbydrop-cli` do not use this type. They talk NXS1 through `NexusClient`.
public final class NearbyNode: @unchecked Sendable {
    public let identity: DeviceIdentity
    public private(set) var listeningPort: UInt16 = 0

    public var pairingHandler: (@Sendable (PairingPrompt) async -> Bool)?
    public var incomingHandler: (@Sendable (IncomingOffer) async -> IncomingDecision)?
    public var progressHandler: (@Sendable (TransferSnapshot) -> Void)?
    public var devicesHandler: (@Sendable ([NearbyDevice]) -> Void)?

    private let store: KeychainIdentityStore
    private let pairing: PairingStore
    private let discovery: DeviceDiscoveryManager
    private let queue = DispatchQueue(label: "nearbydrop.network")
    private let listenerCerts = PeerCertBox()
    private var listener: NWListener?
    private let stateLock = NSLock()
    private var pendingConnections: [NWConnection] = []
    private var handshakeInFlight = false
    private var busyDevices: Set<UUID> = []
    private var links: [UUID: TransferLink] = [:]
    private var flags: [UUID: CancelFlag] = [:]

    public init(paths: AppPaths = .production(), keyTag: String? = nil) throws {
        let store = try KeychainIdentityStore(paths: paths, keyTag: KeyTag.current(explicit: keyTag))
        self.store = store
        identity = store.identity
        pairing = PairingStore(fileURL: paths.trustFile)
        discovery = DeviceDiscoveryManager(identity: store.identity, pairing: pairing)
        discovery.onDevices = { [weak self] devices in
            self?.devicesHandler?(devices)
        }
    }

    public func start(listenPort: UInt16? = nil, discover: Bool = true, loopbackOnly: Bool = false) async throws {
        let parameters = try TLSParameters.make(
            identity: store.secIdentity,
            peerCert: listenerCerts,
            loopbackOnly: loopbackOnly
        )
        let port = NWEndpoint.Port(rawValue: listenPort ?? 0) ?? .any
        let listener = try NWListener(using: parameters, on: port)
        self.listener = listener
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ResumeOnce<Void>()
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listeningPort = listener.port?.rawValue ?? 0
                    if discover {
                        self.discovery.start(listener: listener, bluetooth: !loopbackOnly)
                    }
                    ndLog(.transport, "Listening on port \(self.listeningPort)")
                    gate.resume(continuation, with: .success(()))
                case .failed(let error):
                    ndLog(.error, "Listener failed: \(error)")
                    gate.resume(continuation, with: .failure(error))
                case .cancelled:
                    gate.resume(continuation, with: .failure(NearbyError.closed))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.enqueue(connection)
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        discovery.stop()
    }

    public func send(files: [URL], to device: NearbyDevice) async throws {
        guard device.trust != .blocked else { throw NearbyError.blocked }
        guard TransportSelector.select(device) == .localNetwork, let service = device.lanService else {
            _ = BluetoothTransport()
            ndLog(.discovery, "Transport candidate: BLE")
            throw NearbyError.noLocalNetwork
        }
        ndLog(.discovery, "Transport candidate: LAN")
        let endpoint = try endpoint(for: service)
        try await send(files: files, to: endpoint, expectedPublicKey: device.publicKeyX963, peerName: device.deviceName, loopbackOnly: false)
    }

    public func send(files: [URL], host: String, port: UInt16, loopbackOnly: Bool = false) async throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NearbyError.protocolViolation("Bad port")
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        try await send(files: files, to: endpoint, expectedPublicKey: nil, peerName: host, loopbackOnly: loopbackOnly)
    }

    public func cancel(transferId: UUID) {
        stateLock.lock()
        flags[transferId]?.cancel()
        let link = links[transferId]
        stateLock.unlock()
        link?.close()
    }

    public func trustedDevices() -> [TrustedDeviceRecord] {
        pairing.all()
    }

    public func removeTrusted(deviceId: UUID) {
        pairing.remove(deviceId: deviceId)
        discovery.republish()
    }

    public func block(deviceId: UUID) {
        if let record = pairing.all().first(where: { $0.deviceId == deviceId }) {
            pairing.block(
                deviceId: record.deviceId,
                deviceName: record.deviceName,
                platform: record.platform,
                publicKeyFingerprint: record.publicKeyFingerprint,
                certificateFingerprint: record.certificateFingerprint
            )
        }
        discovery.republish()
    }

    public func rename(_ name: String) throws {
        try store.rename(name)
        discovery.refreshAdvertisement()
    }

    private func send(
        files: [URL],
        to endpoint: NWEndpoint,
        expectedPublicKey: Data?,
        peerName: String,
        loopbackOnly: Bool
    ) async throws {
        let box = PeerCertBox()
        let parameters = try TLSParameters.make(identity: store.secIdentity, peerCert: box, loopbackOnly: loopbackOnly)
        let transport = LocalNetworkTransport(endpoint: endpoint, parameters: parameters)
        ndLog(.transport, "Connecting")
        try await transport.connect()
        guard let certificate = await box.waitForCertificate() else {
            transport.close()
            throw NearbyError.tls("Missing peer certificate")
        }
        let flag = CancelFlag()
        do {
            let peer = try await Handshake.initiate(
                channel: transport,
                identity: identity,
                pairing: pairing,
                tlsCertificateDER: certificate,
                expectedPublicKey: expectedPublicKey
            )
            try claim(peer.deviceId)
            defer { release(peer.deviceId) }
            discovery.republish()
            try await FileTransferSession.send(
                files: files,
                peerName: peer.deviceName.isEmpty ? peerName : peer.deviceName,
                link: transport,
                cancel: flag,
                progress: { [weak self] snapshot in
                    self?.track(snapshot.id, link: transport, flag: flag)
                    self?.progressHandler?(snapshot)
                }
            )
        } catch {
            transport.close()
            throw error
        }
        transport.close()
    }

    private func enqueue(_ connection: NWConnection) {
        queue.async {
            self.pendingConnections.append(connection)
            self.pumpConnections()
        }
    }

    private func pumpConnections() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !handshakeInFlight, !pendingConnections.isEmpty else { return }
        handshakeInFlight = true
        let connection = pendingConnections.removeFirst()
        listenerCerts.set(nil)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let box = self.listenerCerts
                Task {
                    let certificate = await box.waitForCertificate()
                    self.queue.async {
                        self.handshakeInFlight = false
                        self.pumpConnections()
                    }
                    await self.handleIncoming(connection, certificate: certificate)
                }
            case .failed, .cancelled:
                ndLog(.transport, "Connection closed before ready", verbose: true)
                self.handshakeInFlight = false
                self.pumpConnections()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func handleIncoming(_ connection: NWConnection, certificate: Data?) async {
        let channel = FrameChannel(connection: connection)
        channel.start()
        guard let certificate else {
            ndLog(.error, "TLS peer certificate missing")
            channel.close()
            return
        }
        let flag = CancelFlag()
        do {
            let peer = try await Handshake.respond(
                channel: channel,
                identity: identity,
                pairing: pairing,
                tlsCertificateDER: certificate,
                prompt: { [weak self] prompt in
                    guard let handler = self?.pairingHandler else { return false }
                    return await handler(prompt)
                }
            )
            try claim(peer.deviceId)
            defer { release(peer.deviceId) }
            discovery.republish()
            ndLog(.transport, "LAN connection ready")
            try await FileTransferSession.receive(
                link: channel,
                peer: peer,
                cancel: flag,
                progress: { [weak self] snapshot in
                    self?.track(snapshot.id, link: channel, flag: flag)
                    self?.progressHandler?(snapshot)
                },
                offer: { [weak self] offer in
                    guard let handler = self?.incomingHandler else {
                        return IncomingDecision(accepted: false, directory: nil)
                    }
                    return await handler(offer)
                }
            )
        } catch {
            if (error as? NearbyError) != .rejected {
                ndLog(.error, "Incoming session ended: \(error)")
            }
        }
        channel.close()
    }

    private func endpoint(for service: LANService) throws -> NWEndpoint {
        if let host = service.host, let port = service.port, let nwPort = NWEndpoint.Port(rawValue: port) {
            return .hostPort(host: NWEndpoint.Host(host), port: nwPort)
        }
        return .service(name: service.name, type: service.type, domain: service.domain, interface: nil)
    }

    private func claim(_ deviceId: UUID) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        if busyDevices.contains(deviceId) {
            throw NearbyError.busy
        }
        busyDevices.insert(deviceId)
    }

    private func release(_ deviceId: UUID) {
        stateLock.lock()
        busyDevices.remove(deviceId)
        stateLock.unlock()
    }

    private func track(_ transferId: UUID, link: TransferLink, flag: CancelFlag) {
        stateLock.lock()
        links[transferId] = link
        flags[transferId] = flag
        stateLock.unlock()
    }
}

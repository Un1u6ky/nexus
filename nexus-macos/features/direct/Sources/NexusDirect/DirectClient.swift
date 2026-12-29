import CoreBluetooth
import Foundation
import OSLog
#if os(macOS)
import NexusFFI
#endif

/// The Apple device publishes the GATT service. Windows or Android hosts Wi-Fi.
/// All callbacks run on the main queue. Only the selected central reads a reply.
public final class DirectClient: NSObject, CBPeripheralManagerDelegate {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "local.nexus", category: "Bluetooth")
    public static let service = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757305")
    public static let exchange = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757306")
    public enum Failure: Error { case radioUnavailable, timeout, cancelled, rejected }
    public typealias Credentials = (ssid: String, password: String)

    private let core: NexusClient
    private let testPeer: UUID?
    private var manager: CBPeripheralManager?
    private var central: UUID?
    private var peer: UUID?
    private var pair: UUID?
    private var pairDeadline = Date.distantPast
    private var pairLimit = 19
    private var refreshingPresence = false
    private var attempt: UUID?
    private var reply = Data()
    private var expires = Date.distantPast
    private var manual = false
    private var apple = false
    public var confirmIncoming: ((UUID, @escaping (Bool) -> Void) -> Void)?
    public var appleApprove: ((UUID, @escaping (Bool) -> Void) -> Void)?
    public var appleAccepted: ((UUID) -> Void)?
    /// A pairing over this GATT peripheral finished; the device is trusted now.
    public var paired: ((UUID) -> Void)?
    /// False while this device is already setting up or using a direct link.
    public var canPair: (() -> Bool)?
    private var completion: ((Result<Credentials, Error>) -> Void)?
    public var onAdvertising: (() -> Void)?
    var requested: UUID?
    var canJoin: ((UUID, Bool) -> Bool)?
    var approve: ((UUID, Bool) -> Bool)?
    var join: ((UUID, Credentials, [UInt8]) -> Void)?
    var failed: (() -> Void)?

    public init(core: NexusClient, peer: UUID? = nil) {
        self.core = core
        testPeer = peer
    }

    deinit { reset() }

    public func start(_ done: @escaping (Result<Credentials, Error>) -> Void) {
        precondition(testPeer != nil)
        completion = done
        listen()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.finish(.failure(Failure.timeout))
        }
    }

    func listen() {
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    public func cancel() {
        reset()
        if manager?.state == .poweredOn {
            manager?.stopAdvertising()
            manager?.removeAllServices()
        }
        manager?.delegate = nil
        manager = nil
        finish(.failure(Failure.cancelled))
    }

    func reset() {
        if let pair { core.cancelDirect(pair) }
        if let attempt { core.cancelDirect(attempt) }
        pair = nil
        pairLimit = 19
        refreshingPresence = false
        attempt = nil
        central = nil
        peer = nil
        reply = Data()
        manual = false
        apple = false
    }

    private func beginPair(_ seen: UUID, outgoing: Bool, refresh: Bool) throws {
        let id = try core.beginDirectPair(seen, outgoing: outgoing, refresh: refresh)
        pair = id
        pairLimit = 19
        refreshingPresence = refresh
        pairDeadline = Date().addingTimeInterval(refresh ? 30 : 150)
        expires = Date().addingTimeInterval(15)
        expirePair(id)
    }

    // CoreBluetooth has no peripheral disconnect callback for a read/write-only
    // characteristic. A live central keeps polling even while the code is shown.
    private func expirePair(_ id: UUID) {
        guard pair == id else { return }
        let remaining = expires.timeIntervalSinceNow
        guard remaining > 0 else { reset(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
            self?.expirePair(id)
        }
    }

    public func radioUnavailable() {
        reset()
        finish(.failure(Failure.radioUnavailable))
    }

    private func finish(_ result: Result<Credentials, Error>) {
        guard let done = completion else { return }
        completion = nil
        cancel()
        done(result)
    }

    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .unknown { return }
        guard peripheral.state == .poweredOn else {
            return radioUnavailable()
        }
        addService(to: peripheral)
    }

    public func addService(to peripheral: CBPeripheralManager) {
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [
            CBMutableCharacteristic(type: Self.exchange, properties: [.read, .write], value: nil, permissions: [.readable, .writeable])
        ]
        peripheral.add(service)
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { return finish(.failure(error)) }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service]])
    }

    public func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error { return finish(.failure(error)) }
        onAdvertising?()
    }

    private func probe(_ value: Data) throws {
        guard (17...65).contains(value.count), pair == nil, attempt == nil else { throw Failure.rejected }
        let seen = value.dropFirst().prefix(16).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        let id = core.resolvePresence(seen)
        reply = Data([0])
        apple = value.first == 0x16
        if apple {
            guard id != seen, try core.trusted().contains(where: {
                $0.id == id && $0.state == .trusted && ($0.platform == "macos" || $0.platform == "ios")
            }), appleApprove != nil else { throw Failure.rejected }
            peer = id
            reply = Data([1])
            return
        }
        manual = requested == id || value.first == 0x11 || value.first == 0x13 || value.first == 0x15
        if let testPeer {
            guard id == testPeer else { return }
        } else {
            let android = value.first == 0x13 || value.first == 0x14
            let platform = value.first == 0x15 ? "linux" : (android ? "android" : "windows")
            if value.first == 0x14 && requested != id { throw Failure.rejected }
            #if os(iOS)
            guard id != seen, manual, try core.trusted().contains(where: {
                $0.id == id && $0.state == .trusted && $0.platform == platform
            }) else { return }
            #endif
            let name: String
            if android || platform == "linux" {
                guard id != seen, let record = try core.trusted().first(where: {
                    $0.id == id && $0.state == .trusted && $0.platform == platform
                }) else { throw Failure.rejected }
                name = record.name
            } else {
                if id != seen {
                    guard let record = try core.trusted().first(where: {
                        $0.id == id && $0.state == .trusted && $0.platform == "windows"
                    }) else { throw Failure.rejected }
                    name = record.name
                } else {
                    name = String(data: value.dropFirst(17), encoding: .utf8) ?? "Windows"
                }
            }
            Self.log.info("Received Direct presence over GATT (requested: \(self.manual))")
            try core.noteNearby(id: seen, name: name, platform: platform, fingerprint: "")
            guard let target = try core.devices().first(where: { $0.id == id }), !target.lan,
                  target.trust != .blocked, requested == nil || requested == id else { return }
            if target.trust == .unknown {
                guard manual, id == seen else { return }
                let outgoing = value.first != 0x11
                try beginPair(seen, outgoing: outgoing, refresh: false)
                reply = Data([outgoing ? 3 : 2])
                return
            }
            guard manual, canJoin?(id, manual) == true else { return }
        }
        peer = id
        reply = Data([1])
    }

    private func handle(_ value: Data) throws -> (() -> Void)? {
        guard let kind = value.first else { throw Failure.rejected }
        switch kind {
        case 0x10, 0x11, 0x13, 0x14, 0x15, 0x16:
            try probe(value)
        case 0x17, 0x18:
            refreshingPresence = kind == 0x18
            guard value.count == 17, pair == nil, attempt == nil, canPair?() != false else {
                reply = Data([0])
                return nil
            }
            let seen = value.dropFirst().prefix(16).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            guard let local = core.presenceID(), seen != local else {
                reply = Data([0])
                return nil
            }
            try beginPair(seen, outgoing: false, refresh: refreshingPresence)
            peer = nil
            reply = Data([0x02])
        case 0x20:
            guard value.count <= 129 else { throw Failure.rejected }
            if let pair {
                // Keep replies small for legacy centrals until a larger write arrives.
                pairLimit = max(pairLimit, value.count - 1)
                let (output, done) = try core.pairDirect(pair, input: Data(value.dropFirst()), limit: pairLimit)
                if let done {
                    self.pair = nil
                    peer = done
                    reply = Data([0x21])
                    expires = Date().addingTimeInterval(5)
                    DispatchQueue.main.async { [weak self] in self?.paired?(done) }
                } else {
                    reply = Data([0x20]) + output
                    expires = min(pairDeadline, Date().addingTimeInterval(15))
                }
            } else if reply != Data([0x21]) || value.count != 1 { throw Failure.rejected }
        case 1, 3, 5:
            guard let peer, value.count == (kind == 5 && !apple ? 21 : 17) else {
                throw Failure.rejected
            }
            if attempt == nil {
                #if os(iOS)
                attempt = try core.beginDirectClient(peer, saved: !apple && !HotspotDirect.enabled)
                #else
                attempt = try core.beginDirectClient(peer)
                #endif
            }
            guard let attempt else { throw Failure.rejected }
            if kind == 5 && reply == Data([0x12]) {
                throw Failure.rejected
            }
            let result = try core.directStep(attempt, packet: Data(value.prefix(17)))
            if kind == 3 && testPeer == nil {
                // Return the ATT write immediately, even if consent takes several seconds.
                reply = Data([0x12])
                return { [weak self] in
                    guard let self, self.attempt == attempt else { return }
                    if self.apple {
                        self.appleApprove?(peer) { [weak self] allowed in
                            guard let self, self.attempt == attempt else { return }
                            if allowed { self.reply = result }
                            else { self.reset() }
                        }
                        return
                    }
                    let decide: (Bool) -> Void = { [weak self] allow in
                        guard let self, self.attempt == attempt else { return }
                        let allowed = allow && self.approve?(peer, self.manual) == true
                        guard self.attempt == attempt else { return }
                        if allowed { self.reply = result }
                        else { self.reset(); self.failed?() }
                    }
                    if self.requested != peer, let confirm = self.confirmIncoming { confirm(peer, decide) }
                    else { decide(true) }
                }
            }
            reply = result
            if kind == 5 {
                if apple {
                    reset()
                    appleAccepted?(peer)
                    return nil
                }
                let credentials = try core.directCredentials(attempt)
                if testPeer != nil { return { self.finish(.success(credentials)) } }
                self.attempt = nil
                reset()
                join?(attempt, credentials, Array(value.suffix(4)))
            }
        default: throw Failure.rejected
        }
        return nil
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        if expires < Date() { reset() }
        guard first.characteristic.uuid == Self.exchange, central == nil || central == first.central.identifier else {
            return peripheral.respond(to: first, withResult: .requestNotSupported)
        }
        // CoreBluetooth delivers an ATT long write as a batch of fragments.
        // Treat it as one message and answer the batch through its first request.
        guard let value = DirectWrite.assemble(requests.map {
            guard $0.characteristic.uuid == Self.exchange, $0.central.identifier == first.central.identifier,
                  let bytes = $0.value else { return nil }
            return (offset: $0.offset, bytes: bytes)
        }) else {
            Self.log.error("Rejected malformed Direct GATT write")
            return peripheral.respond(to: first, withResult: .invalidOffset)
        }
        do {
            central = first.central.identifier
            if pair == nil { expires = Date().addingTimeInterval(10) }
            let action = try handle(value)
            if reply == Data([0x12]) { expires = Date().addingTimeInterval(30) }
            peripheral.respond(to: first, withResult: .success)
            if let action { DispatchQueue.main.async(execute: action) }
        } catch {
            Self.log.error("Direct GATT message \(value.first ?? 0) failed: \(String(describing: error), privacy: .private)")
            // An automatic probe must never trigger the system Bluetooth pairing UI.
            peripheral.respond(to: first, withResult: refreshingPresence ? .requestNotSupported : .insufficientAuthentication)
            let notify = manual
            reset()
            if notify { failed?() }
            finish(.failure(error))
        }
    }

    public func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard request.characteristic.uuid == Self.exchange else {
            return peripheral.respond(to: request, withResult: .requestNotSupported)
        }
        if expires < Date() { reset() }
        let data: Data
        if central == nil, let id = core.presenceID() {
            data = withUnsafeBytes(of: id.uuid) { Data($0) }
        } else if request.central.identifier == central && !reply.isEmpty {
            data = reply
        } else {
            return peripheral.respond(to: request, withResult: .requestNotSupported)
        }
        guard request.offset <= data.count else { return peripheral.respond(to: request, withResult: .invalidOffset) }
        request.value = Data(data.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
        if reply == Data([0]) { reset() }
    }
}

/// Manual pairing (0x17) or trusted-only presence refresh (0x18) as the BLE central.
public final class DirectPairingCentral: NSObject, CBPeripheralDelegate {
    private enum Stage { case presence, probeWrite, probeReply, pairWrite, pairReply }
    private static let nearbyService = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757301")
    private let core: NexusClient
    private let central: CBCentralManager
    public let peripheral: CBPeripheral
    private let expected: UUID
    private let refresh: Bool
    private let queue: DispatchQueue
    private let done: (Bool, UUID?) -> Void
    private let exchange = DirectClient.exchange
    private var stage = Stage.presence
    private var characteristic: CBCharacteristic?
    private var candidates = 0
    private var seen: UUID?
    private var attempt: UUID?
    private var localPeer: UUID?
    private var remoteDone = false
    private var pendingInput = Data()
    private var finished = false
    private var timeout: DispatchWorkItem?

    public init(core: NexusClient, central: CBCentralManager, peripheral: CBPeripheral, expected: UUID,
                queue: DispatchQueue, refresh: Bool = false, done: @escaping (Bool, UUID?) -> Void) {
        self.core = core
        self.central = central
        self.peripheral = peripheral
        self.expected = expected
        self.refresh = refresh
        self.queue = queue
        self.done = done
    }

    public func start() {
        guard !finished else { return }
        peripheral.delegate = self
        let token = DispatchWorkItem { [weak self] in self?.fail() }
        timeout = token
        queue.asyncAfter(deadline: .now() + (refresh ? 35 : 150), execute: token)
        if peripheral.state == .connected {
            discover()
        } else {
            central.connect(peripheral)
        }
    }

    public func connected() {
        guard !finished else { return }
        discover()
    }

    public func connectionLost() {
        guard !finished else { return }
        fail()
    }

    private func discover() {
        guard !finished else { return }
        peripheral.discoverServices([DirectClient.service, Self.nearbyService])
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finished, peripheral === self.peripheral else { return }
        if error != nil { fail(); return }
        let services = (peripheral.services ?? []).filter {
            $0.uuid == DirectClient.service || $0.uuid == Self.nearbyService
        }
        guard !services.isEmpty else { fail(); return }
        candidates = services.count
        for service in services {
            peripheral.discoverCharacteristics([exchange], for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard !finished, peripheral === self.peripheral else { return }
        if characteristic == nil, let found = service.characteristics?.first(where: { $0.uuid == exchange }) {
            characteristic = found
            stage = .presence
            peripheral.readValue(for: found)
            return
        }
        candidates -= 1
        if candidates <= 0 && characteristic == nil { fail() }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard !finished, peripheral === self.peripheral, characteristic.uuid == exchange else { return }
        if error != nil { fail(); return }
        switch stage {
        case .probeWrite:
            stage = .probeReply
            peripheral.readValue(for: characteristic)
        case .pairWrite:
            stage = .pairReply
            peripheral.readValue(for: characteristic)
        default:
            fail()
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard !finished, peripheral === self.peripheral, characteristic.uuid == exchange else { return }
        if error != nil || characteristic.value == nil { fail(); return }
        let value = characteristic.value ?? Data()
        switch stage {
        case .presence:
            guard value.count == 16 else { fail(); return }
            let id = value.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            guard id == expected || core.resolvePresence(id) == expected else { fail(); return }
            guard let local = core.presenceID(), local != id else { fail(); return }
            seen = id
            stage = .probeWrite
            let probe = Data([refresh ? 0x18 : 0x17]) + withUnsafeBytes(of: local.uuid) { Data($0) }
            peripheral.writeValue(probe, for: characteristic, type: .withResponse)
        case .probeReply:
            guard value == Data([0x02]), let seen else { fail(); return }
            do { attempt = try core.beginDirectPair(seen, outgoing: true, refresh: refresh) } catch { fail(); return }
            pendingInput = Data()
            localPeer = nil
            remoteDone = false
            pump(characteristic)
        case .pairReply:
            if value == Data([0x21]) {
                remoteDone = true
                pendingInput = Data()
            } else if value.first == 0x20 {
                remoteDone = false
                pendingInput = Data(value.dropFirst())
            } else {
                fail(); return
            }
            if localPeer != nil && !pendingInput.isEmpty { fail(); return }
            pump(characteristic)
        default:
            fail()
        }
    }

    private func pump(_ characteristic: CBCharacteristic) {
        guard !finished else { return }
        if remoteDone, let localPeer {
            finish(localPeer)
            return
        }
        var output = Data()
        if localPeer == nil {
            // The unfragmented ATT payload excludes the opcode and handle. Reserve a byte for 0x20.
            let limit = peripheral.maximumWriteValueLength(for: .withoutResponse) - 1
            guard let attempt, let result = try? core.pairDirect(attempt, input: pendingInput, limit: limit) else {
                fail(); return
            }
            pendingInput = Data()
            output = result.0
            localPeer = result.1
        }
        if remoteDone, let localPeer {
            finish(localPeer)
            return
        }
        stage = .pairWrite
        if output.isEmpty && pendingInput.isEmpty {
            queue.asyncAfter(deadline: .now() + 0.1) { [weak self, weak peripheral] in
                guard let self, !self.finished, self.stage == .pairWrite, let peripheral else { return }
                peripheral.writeValue(Data([0x20]), for: characteristic, type: .withResponse)
            }
        } else {
            peripheral.writeValue(Data([0x20]) + output, for: characteristic, type: .withResponse)
        }
    }

    private func finish(_ peer: UUID) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        attempt = nil
        peripheral.delegate = nil
        central.cancelPeripheralConnection(peripheral)
        done(true, peer)
    }

    private func fail() {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        if let attempt { core.cancelDirect(attempt) }
        attempt = nil
        peripheral.delegate = nil
        central.cancelPeripheralConnection(peripheral)
        done(false, nil)
    }
}

/// One outgoing BLE exchange, hosted by the ordinary nearby radio.
public final class DirectRequest {
    private let core: NexusClient
    public let peer: UUID
    private let apple: Bool
    private var stage = 0
    private var attempt: UUID?
    public init(core: NexusClient, peer: UUID, apple: Bool) {
        self.core = core
        self.peer = peer
        self.apple = apple
    }

    public func next(_ value: Data) throws -> Data? {
        if value == Data([0x12]) { return nil }
        let sent: Data
        switch stage {
        case 0:
            guard value.count == 16, let own = core.presenceID(),
                  core.resolvePresence(value.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }) == peer else {
                throw DirectClient.Failure.rejected
            }
            sent = Data([apple ? 0x16 : 0x14]) + withUnsafeBytes(of: own.uuid) { Data($0) }
        case 1:
            guard value == Data([1]) else { throw DirectClient.Failure.rejected }
            let (key, packet) = try core.beginDirectHost(peer)
            attempt = key
            sent = packet
        case 2, 3:
            guard let attempt else { throw DirectClient.Failure.rejected }
            sent = try core.directStep(attempt, packet: value)
        default: throw DirectClient.Failure.rejected
        }
        stage += 1
        return sent
    }

    public var finished: Bool { apple ? stage == 4 : stage == 1 }
    public func cancel() { if let attempt { core.cancelDirect(attempt) }; attempt = nil }
    deinit { cancel() }
}

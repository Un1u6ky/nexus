import CoreBluetooth
import Foundation
import OSLog
import NexusFFI

/// Mac advertises even when the Windows adapter can only be a BLE central.
/// All callbacks run on the main queue. Only the selected central reads a reply.
public final class DirectClient: NSObject, CBPeripheralManagerDelegate {
    private static let log = Logger(subsystem: "local.nexus.macos", category: "Bluetooth")
    static let service = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757305")
    public static let exchange = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757306")
    public enum Failure: Error { case radioUnavailable, timeout, cancelled, rejected }
    public typealias Credentials = (ssid: String, password: String)

    private let core: NexusClient
    private let testPeer: UUID?
    private var manager: CBPeripheralManager?
    private var central: UUID?
    private var peer: UUID?
    private var pair: UUID?
    private var attempt: UUID?
    private var reply = Data()
    private var expires = Date.distantPast
    private var manual = false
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

    private func reset() {
        if let pair { core.cancelDirect(pair) }
        if let attempt { core.cancelDirect(attempt) }
        pair = nil
        attempt = nil
        central = nil
        peer = nil
        reply = Data()
        manual = false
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
            reset()
            return finish(.failure(Failure.radioUnavailable))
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
        manual = requested == id || value.first == 0x11
        if let testPeer {
            guard id == testPeer else { return }
        } else {
            let name = String(data: value.dropFirst(17), encoding: .utf8) ?? "Windows"
            Self.log.info("Received Direct presence over GATT (requested: \(self.manual))")
            try core.noteNearby(id: seen, name: name, platform: "windows", fingerprint: "")
            guard let target = try core.devices().first(where: { $0.id == id }), !target.lan,
                  target.trust != .blocked, requested == nil || requested == id else { return }
            if target.trust == .unknown {
                guard manual, id == seen else { return }
                let outgoing = value.first != 0x11
                pair = try core.beginDirectPair(seen, outgoing: outgoing)
                reply = Data([outgoing ? 3 : 2])
                return
            }
            guard canJoin?(id, manual) == true else { return }
        }
        peer = id
        reply = Data([1])
    }

    private func handle(_ value: Data) throws -> (() -> Void)? {
        guard let kind = value.first else { throw Failure.rejected }
        switch kind {
        case 0x10, 0x11:
            try probe(value)
        case 0x20:
            guard value.count <= 129 else { throw Failure.rejected }
            if let pair {
                let (output, done) = try core.pairDirect(pair, input: Data(value.dropFirst()))
                if let done {
                    self.pair = nil
                    peer = done
                    reply = Data([0x21])
                } else {
                    reply = Data([0x20]) + output
                }
            } else if reply != Data([0x21]) || value.count != 1 { throw Failure.rejected }
        case 1, 3, 5:
            guard let peer, value.count == (kind == 5 ? 21 : 17) else { throw Failure.rejected }
            if attempt == nil { attempt = try core.beginDirectClient(peer) }
            guard let attempt else { throw Failure.rejected }
            let result = try core.directStep(attempt, packet: Data(value.prefix(17)))
            if kind == 3 && testPeer == nil {
                // Return the ATT write immediately, even if consent takes several seconds.
                reply = Data([0x12])
                return { [weak self] in
                    guard let self, self.attempt == attempt else { return }
                    let allowed = self.approve?(peer, self.manual) == true
                    guard self.attempt == attempt else { return }
                    if allowed { self.reply = result }
                    else { self.reset(); self.failed?() }
                }
            }
            reply = result
            if kind == 5 {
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
            expires = Date().addingTimeInterval(10)
            let action = try handle(value)
            if reply == Data([0x12]) { expires = Date().addingTimeInterval(30) }
            peripheral.respond(to: first, withResult: .success)
            if let action { DispatchQueue.main.async(execute: action) }
        } catch {
            Self.log.error("Direct GATT message \(value.first ?? 0) failed: \(String(describing: error), privacy: .private)")
            peripheral.respond(to: first, withResult: .insufficientAuthentication)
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

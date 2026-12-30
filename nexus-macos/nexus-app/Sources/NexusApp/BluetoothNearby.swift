import CoreBluetooth
import Darwin
import Foundation
import OSLog
import NexusCore
import NexusFFI
import NexusFindDevice
import NexusDirect

struct NearbyAdvertisement {
    var id: UUID
    var name: String
    var platform: String
    var hosts: String
    var listenPort: UInt16
}

/// Radio only. The characteristic carries an address. File bytes never use this socket.
final class BluetoothNearby: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    static let findPacket = 155
    static let service = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757301")
    static let info = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757302")
    static let find = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757303")
    static let link = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757304")

    var onNearby: ((NearbyAdvertisement) -> Void)?
    var onFind: ((Data) -> Void)?
    /// The signal strength of every advertisement from a known Nexus device, while `watchSignal` is on.
    var onSignal: ((UUID, Int) -> Void)?
    /// Scan with every advertisement reported, not only the first one, so the signal of a phone can be followed.
    var watchSignal = false {
        didSet {
            guard watchSignal != oldValue, let central, central.state == .poweredOn else { return }
            central.stopScan()
            scan(central)
        }
    }
    private var lastNearby: [UUID: Date] = [:]

    private var central: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    /// The rotating id from the core, advertised instead of the device id, and the way back from a sighted
    /// id to a trusted device. Without them the advertisement carries a random id for this launch.
    var presence: (() -> UUID?)?
    var resolve: ((UUID) -> UUID)?
    private let fallbackPresence = UUID()
    private var linkCharacteristic: CBMutableCharacteristic?
    private var linked = LinkFind()
    private var rescan: DispatchSourceTimer?
    private var deviceName = "Nexus"
    private var listenPort: UInt16 = 0
    private var seen: [UUID: CBPeripheral] = [:]
    private var peripheralOf: [UUID: CBPeripheral] = [:]
    private var nexusOf: [UUID: UUID] = [:]
    private var pending: [UUID: Data] = [:]
    private var findParts: [UUID: Data] = [:]
    private var connectingSince: [UUID: Date] = [:]
    /// The read under way for each peripheral, so a read that hung can be given up.
    private var reading: [UUID: UUID] = [:]
    weak var direct: DirectClient?
    private var wake: (peripheral: CBPeripheral, service: CBUUID, request: DirectRequest, token: UUID, done: (Bool) -> Void)?
    private var pairer: DirectPairingCentral?

    func requestPair(_ id: UUID, core: NexusClient, refresh: Bool = false, done: @escaping (Bool, UUID?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let central = self.central, central.state == .poweredOn,
                  let peripheral = self.peripheralOf[id], self.pairer == nil, self.wake == nil else {
                DispatchQueue.main.async { done(false, nil) }
                return
            }
            self.reading[peripheral.identifier] = nil
            let helper = DirectPairingCentral(core: core, central: central, peripheral: peripheral,
                                              expected: id, queue: .main, refresh: refresh) { [weak self] ok, peer in
                guard let self else { done(ok, peer); return }
                self.pairer = nil
                if let peer, ok { self.peripheralOf[peer] = peripheral }
                self.seen[peripheral.identifier] = nil
                self.reading[peripheral.identifier] = nil
                peripheral.delegate = self
                DispatchQueue.main.async { done(ok, peer) }
            }
            self.pairer = helper
            helper.start()
        }
    }

    func requestDirect(_ request: DirectRequest, windows: Bool, done: @escaping (Bool) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let central = self.central, central.state == .poweredOn,
                  let peripheral = self.peripheralOf[request.peer], self.wake == nil else {
                DispatchQueue.main.async { done(false) }
                return
            }
            let token = UUID()
            let service = windows ? Self.service : DirectClient.service
            self.wake = (peripheral, service, request, token, done)
            self.reading[peripheral.identifier] = nil
            peripheral.delegate = self
            if peripheral.state == .connected { peripheral.discoverServices([service]) }
            else { central.connect(peripheral) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 35) { [weak self] in
                if self?.wake?.token == token { self?.finishWake(false) }
            }
        }
    }

    private func finishWake(_ ok: Bool) {
        guard let wake else { return }
        self.wake = nil
        wake.request.cancel()
        central?.cancelPeripheralConnection(wake.peripheral)
        DispatchQueue.main.async { wake.done(ok) }
    }

    private let bluetoothLog = Logger(subsystem: "local.nexus.macos", category: "Bluetooth")
    private var infoAt: [UUID: Date] = [:]
    private var linuxPresenceAt: [UUID: Date] = [:]
    private var infoFailed: [UUID: Date] = [:]

    func ring(device: UUID, packet: Data) {
        pending[device] = packet
        if ringLinked(device) { return }
        if let peripheral = peripheralOf[device], peripheral.state == .connecting {
            // A connect to an old address never times out. After a few seconds drop it and look for the device again.
            guard let started = connectingSince[device], Date().timeIntervalSince(started) > 5 else { return }
            connectingSince[device] = nil
            central?.cancelPeripheralConnection(peripheral)
            seen[peripheral.identifier] = nil
        } else if let peripheral = peripheralOf[device], let central {
            peripheral.delegate = self
            if peripheral.state == .connected {
                peripheral.discoverServices([Self.service])
            } else {
                connectingSince[device] = Date()
                central.connect(peripheral)
                watchRing(device, peripheral)
            }
            return
        }
        seen.removeAll()
        guard let central, central.state == .poweredOn else { return }
        central.stopScan()
        scan(central)
    }

    /// A phone draws a new Bluetooth address now and then, and a connect to the old one never ends: the ring
    /// waited until it was pressed again. After a few seconds without a link, look for the device anew; the
    /// scan connects to it as soon as it is heard, with the ring still pending.
    private func watchRing(_ device: UUID, _ peripheral: CBPeripheral) {
        DispatchQueue.main.asyncAfter(deadline: .now() + RadioTiming.ringLinkSeconds) { [weak self] in
            guard let self, RadioTiming.ringLooksAgain(pending: self.pending[device] != nil, connected: peripheral.state == .connected) else { return }
            self.central?.cancelPeripheralConnection(peripheral)
            self.connectingSince[device] = nil
            if self.peripheralOf[device] === peripheral {
                self.peripheralOf[device] = nil
            }
            self.seen.removeAll()
            guard let central = self.central, central.state == .poweredOn else { return }
            central.stopScan()
            self.scan(central)
        }
    }

    private func scan(_ central: CBCentralManager) {
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: watchSignal])
        watchScan()
    }

    /// Without duplicates CoreBluetooth reports each device once per scan. A phone was read when first heard
    /// and never again, so it dropped off Bluetooth until its address changed. The scan starts over every
    /// 20 seconds, the time between reads, so each device nearby is heard and read again.
    private func watchScan() {
        guard rescan == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + RadioTiming.rescanSeconds, repeating: RadioTiming.rescanSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, RadioTiming.rescans(watchingSignal: self.watchSignal), let central = self.central, central.state == .poweredOn else { return }
            central.stopScan()
            central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
        timer.resume()
        rescan = timer
    }

    func start(name: String, listenPort: UInt16) {
        deviceName = name
        self.listenPort = listenPort
        central = CBCentralManager(delegate: self, queue: .main)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    private func ringLinked(_ device: UUID) -> Bool {
        guard let packet = pending[device], let manager = peripheralManager, manager.state == .poweredOn,
              let link = linkCharacteristic, let id = linked.central(for: device),
              let central = link.subscribedCentrals?.first(where: { $0.identifier == id }),
              linked.enqueue(packet, for: id, limit: central.maximumUpdateValueLength) else { return false }
        pending[device] = nil
        flush(manager, link, central)
        return true
    }

    private func flush(_ manager: CBPeripheralManager, _ link: CBMutableCharacteristic, _ central: CBCentral) {
        linked.drain(central.identifier) { piece in
            manager.updateValue(piece, for: link, onSubscribedCentrals: [central])
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard let link = linkCharacteristic else { return }
        for central in link.subscribedCentrals ?? [] { flush(peripheral, link, central) }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        if characteristic.uuid == Self.link { linked.forget(central.identifier) }
    }

    func rename(_ name: String) {
        deviceName = name
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { pairer?.connectionLost(); return }
        scan(central)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        linked = LinkFind()
        linkCharacteristic = nil
        guard peripheral.state == .poweredOn else { direct?.radioUnavailable(); return }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard pairer?.peripheral !== peripheral, wake?.peripheral !== peripheral else { return }
        let fallback = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let ours = manufacturer.map { Self.nexusManufacturer($0) } ?? false
        let parsed = ours ? manufacturer.flatMap { resolvedSighting(from: $0, fallbackName: fallback) } : nil
        if let id = parsed?.id ?? nexusOf[peripheral.identifier], RSSI.intValue != 127, RSSI.intValue < 0 {
            onSignal?(id, RSSI.intValue)
        }
        if let sighting = parsed {
            remember(peripheral, nexus: sighting.id)
            if watchSignal, let last = lastNearby[sighting.id], Date().timeIntervalSince(last) < 2, pending[sighting.id] == nil {
                // Every advertisement arrives while the signal is followed; the core needs the address only now and then.
                return
            }
            lastNearby[sighting.id] = Date()
            if sighting.hosts.isEmpty {
                // `remember` has just marked the peripheral as seen, so `seen` cannot tell whether a read is
                // under way: a phone that advertised without addresses was never read and stayed off BLE.
                if RadioTiming.readsAdvertised(due: infoDue(sighting.id), reading: reading[peripheral.identifier] != nil) {
                    read(peripheral, central)
                }
            } else {
                infoAt[sighting.id] = Date()
                onNearby?(sighting)
            }
            if pending[sighting.id] != nil {
                peripheral.delegate = self
                central.connect(peripheral)
            }
            return
        }
        guard ours || services.contains(Self.service) else { return }
        guard seen[peripheral.identifier] == nil else { return }
        if let known = nexusOf[peripheral.identifier], pending[known] == nil,
           let received = linuxPresenceAt[known],
           Date().timeIntervalSince(received) < RadioTiming.linuxRefreshSeconds {
            // Keep the peripheral for a user-initiated Direct connection or confirmation.
            peripheralOf[known] = peripheral
            return
        }
        // A Windows PC advertises only the service. Reading its info on every advertisement kept a link to it
        // open nearly all the time, and the PC stopped answering both this Mac and its own reads.
        if let known = nexusOf[peripheral.identifier], pending[known] == nil,
           linked.central(for: known) != nil || !infoDue(known) {
            return
        }
        read(peripheral, central)
    }

    /// Connects to read the device's info. A connect never times out, and a link that hung kept the device in
    /// `seen`: it was never read again and lost BLE until Nexus restarted (seen with a Linux PC that was
    /// connecting to this Mac at the same moment). After `readLinkSeconds` the read is given up.
    private func read(_ peripheral: CBPeripheral, _ central: CBCentralManager) {
        guard pairer?.peripheral !== peripheral, wake?.peripheral !== peripheral else { return }
        seen[peripheral.identifier] = peripheral
        peripheral.delegate = self
        let attempt = UUID()
        reading[peripheral.identifier] = attempt
        central.connect(peripheral)
        DispatchQueue.main.asyncAfter(deadline: .now() + RadioTiming.readLinkSeconds) { [weak self] in
            guard let self else { return }
            let ringPending = self.nexusOf[peripheral.identifier].map { self.pending[$0] != nil } ?? false
            guard RadioTiming.readGivesUp(stillReading: self.reading[peripheral.identifier] == attempt, ringPending: ringPending) else { return }
            self.reading[peripheral.identifier] = nil
            if let nexus = self.nexusOf[peripheral.identifier] {
                self.infoFailed[nexus] = Date()
            }
            self.central?.cancelPeripheralConnection(peripheral)
            self.seen[peripheral.identifier] = nil
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if let pairer, pairer.peripheral === peripheral {
            pairer.connected()
            return
        }
        peripheral.discoverServices([wake.flatMap { $0.peripheral === peripheral ? $0.service : nil } ?? Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if let pairer, pairer.peripheral === peripheral {
            pairer.connectionLost()
            return
        }
        reading[peripheral.identifier] = nil
        if let nexus = nexusOf[peripheral.identifier] {
            infoFailed[nexus] = Date()
        }
        seen[peripheral.identifier] = nil
    }

    /// A phone whose Bluetooth went off and on drops the link without an answer. It is read again when it is back.
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if let pairer, pairer.peripheral === peripheral {
            pairer.connectionLost()
            return
        }
        reading[peripheral.identifier] = nil
        seen[peripheral.identifier] = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let wake, wake.peripheral === peripheral {
            guard let service = peripheral.services?.first(where: { $0.uuid == wake.service }) else { finishWake(false); return }
            peripheral.discoverCharacteristics([DirectClient.exchange], for: service)
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            // No Nexus service: let go, or the device stays marked as being read.
            reading[peripheral.identifier] = nil
            central?.cancelPeripheralConnection(peripheral)
            seen[peripheral.identifier] = nil
            return
        }
        peripheral.discoverCharacteristics([Self.info, Self.find], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let wake, wake.peripheral === peripheral {
            guard let characteristic = service.characteristics?.first(where: { $0.uuid == DirectClient.exchange }) else { finishWake(false); return }
            peripheral.readValue(for: characteristic)
            return
        }
        if let nexus = nexusOf[peripheral.identifier], let packet = pending[nexus], let find = service.characteristics?.first(where: { $0.uuid == Self.find }) {
            peripheral.writeValue(packet, for: find, type: .withResponse)
        }
        if let characteristic = service.characteristics?.first(where: { $0.uuid == Self.info }) {
            peripheral.readValue(for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let wake, wake.peripheral === peripheral, characteristic.uuid == DirectClient.exchange {
            guard error == nil, let value = characteristic.value else { finishWake(false); return }
            do {
                if let packet = try wake.request.next(value) {
                    peripheral.writeValue(packet, for: characteristic, type: .withResponse)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        if self?.wake?.token == wake.token { peripheral.readValue(for: characteristic) }
                    }
                }
            } catch { finishWake(false) }
            return
        }
        guard characteristic.uuid == Self.info else { return }
        reading[peripheral.identifier] = nil
        if let data = characteristic.value, let sighting = resolvedSighting(from: data, fallbackName: peripheral.name) {
            remember(peripheral, nexus: sighting.id)
            infoAt[sighting.id] = Date()
            infoFailed[sighting.id] = nil
            onNearby?(sighting)
            if let packet = pending[sighting.id], let find = characteristic.service?.characteristics?.first(where: { $0.uuid == Self.find }) {
                peripheral.writeValue(packet, for: find, type: .withResponse)
                return
            }
        }
        if nexusOf[peripheral.identifier].map({ pending[$0] == nil }) ?? true {
            central?.cancelPeripheralConnection(peripheral)
            seen[peripheral.identifier] = nil
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let wake, wake.peripheral === peripheral, characteristic.uuid == DirectClient.exchange {
            if error != nil { finishWake(false) }
            else if wake.request.finished { finishWake(true) }
            else { peripheral.readValue(for: characteristic) }
            return
        }
        guard characteristic.uuid == Self.find, let nexus = nexusOf[peripheral.identifier] else { return }
        if error == nil {
            pending[nexus] = nil
        }
        central?.cancelPeripheralConnection(peripheral)
        seen[peripheral.identifier] = nil
    }

    /// Anyone in range can write the Find characteristic before any pairing, and the core checks a packet only
    /// once it is whole. So nothing here grows past one packet per central or past a few centrals: before, an
    /// offset far past the packet, or a stream of new centrals, grew `findParts` without end.
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        // macOS takes one answer for the whole batch, given with its first request.
        guard let first = requests.first else { return }
        if first.characteristic.uuid == DirectClient.exchange, let direct {
            direct.peripheralManager(peripheral, didReceiveWrite: requests)
            return
        }
        if first.characteristic.uuid == Self.link {
            let sighting = linkSighting(requests)
            peripheral.respond(to: first, withResult: sighting == nil ? .invalidAttributeValueLength : .success)
            if let sighting {
                bluetoothLog.info("Received desktop presence over GATT")
                if sighting.platform == "linux" {
                    // Linux writes back over its short Info connection. Connecting
                    // back for the same data can block other peers on older radios.
                    nexusOf[first.central.identifier] = sighting.id
                    linuxPresenceAt[sighting.id] = Date()
                    linuxPresenceAt = linuxPresenceAt.filter { Date().timeIntervalSince($0.value) < RadioTiming.linuxRefreshSeconds }
                }
                if sighting.platform == "windows",
                   linkCharacteristic?.subscribedCentrals?.contains(where: { $0.identifier == first.central.identifier }) == true {
                    // This PC already sent the info we would connect back to read.
                    // On dual-role adapters a second connection can stall both directions.
                    nexusOf[first.central.identifier] = sighting.id
                    infoAt[sighting.id] = Date()
                    infoFailed[sighting.id] = nil
                    linked.note(central: first.central.identifier, device: sighting.id)
                    _ = ringLinked(sighting.id)
                }
                onNearby?(sighting)
            }
            return
        }
        var result = CBATTError.Code.success
        var whole: [Data] = []
        for request in requests {
            guard request.characteristic.uuid == Self.find, let value = request.value else {
                result = .attributeNotFound
                break
            }
            switch FindWrites.write(&findParts, central: request.central.identifier, offset: request.offset, value: value, size: Self.findPacket) {
            case .refused:
                result = .invalidOffset
            case .waiting:
                break
            case .packet(let packet):
                whole.append(packet)
            }
            if result != .success { break }
        }
        peripheral.respond(to: first, withResult: result)
        guard result == .success else { return }
        whole.forEach { onFind?($0) }
    }

    private func linkSighting(_ requests: [CBATTRequest]) -> NearbyAdvertisement? {
        var data = Data()
        for request in requests.sorted(by: { $0.offset < $1.offset }) {
            guard request.characteristic.uuid == Self.link, request.offset == data.count,
                  let value = request.value, value.count <= 512 - data.count else { return nil }
            data.append(value)
        }
        guard data.count >= 21, data[0] == 2, data[1] == 2 || data[1] == 3 else { return nil }
        return resolvedSighting(from: data, fallbackName: nil)
    }

    private func infoDue(_ id: UUID) -> Bool {
        if let failed = infoFailed[id], Date().timeIntervalSince(failed) < 5 { return false }
        guard let known = infoAt[id] else { return true }
        return Date().timeIntervalSince(known) >= RadioTiming.readAgainSeconds
    }

    private func remember(_ peripheral: CBPeripheral, nexus: UUID) {
        peripheralOf[nexus] = peripheral
        nexusOf[peripheral.identifier] = nexus
        // `seen` is for an open read or link only. An advertisement with data needs no connection,
        // and marking it here blocked the link when the same phone later advertised without data.
    }

    private func publish() {
        guard let peripheralManager, peripheralManager.state == .poweredOn else { return }
        peripheralManager.stopAdvertising()
        peripheralManager.removeAllServices()
        // A rotating ID or rename must not tear down Find subscriptions or an in-flight Direct handshake.
        let characteristic = CBMutableCharacteristic(type: Self.info, properties: [.read], value: nil, permissions: [.readable])
        let find = CBMutableCharacteristic(type: Self.find, properties: [.write], value: nil, permissions: [.writeable])
        let link = CBMutableCharacteristic(type: Self.link, properties: [.write, .notify], value: nil, permissions: [.writeable])
        linkCharacteristic = link
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [characteristic, find, link]
        peripheralManager.add(service)
    }

    // CoreBluetooth has one advertisement per app. Keep the standard service
    // visible to every client, and expose Direct on that same GATT server.
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if error != nil { bluetoothLog.error("Could not add Nexus GATT service") }
        if service.uuid == Self.service, let direct {
            direct.addService(to: peripheral)
            return
        }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [Self.service]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if error == nil { bluetoothLog.info("Advertising Nexus presence") }
        else { bluetoothLog.error("Could not advertise Nexus presence") }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == Self.info {
            let payload = presencePayload()
            guard request.offset <= payload.count else { return peripheral.respond(to: request, withResult: .invalidOffset) }
            request.value = Data(payload.dropFirst(request.offset))
            return peripheral.respond(to: request, withResult: .success)
        }
        guard let direct, request.characteristic.uuid == DirectClient.exchange else {
            return peripheral.respond(to: request, withResult: .requestNotSupported)
        }
        direct.peripheralManager(peripheral, didReceiveRead: request)
    }

    private func presencePayload() -> Data {
        let advertisedId = presence?() ?? fallbackPresence
        let addresses = Self.ipv4Addresses()
        var payload = Data([2, 1])
        payload.append(contentsOf: withUnsafeBytes(of: advertisedId.uuid) { Array($0) })
        var listen = listenPort.bigEndian
        payload.append(contentsOf: withUnsafeBytes(of: &listen) { Array($0) })
        payload.append(UInt8(addresses.count))
        for address in addresses {
            payload.append(address)
        }
        payload.append(contentsOf: Data(deviceName.utf8))
        return payload
    }

    /// A parsed advertisement with its id turned back into a trusted device's id when the core knows it.
    private func resolvedSighting(from data: Data, fallbackName: String?) -> NearbyAdvertisement? {
        guard var parsed = Self.parse(data, fallbackName: fallbackName) else { return nil }
        if let resolve {
            parsed.id = resolve(parsed.id)
        }
        return parsed
    }

    private static func parse(_ data: Data, fallbackName: String?) -> NearbyAdvertisement? {
        var bytes = [UInt8](data)
        if bytes.count >= 2, bytes[0] == 0x58, bytes[1] == 0x4E {
            bytes.removeFirst(2)
        }
        if bytes.count >= 2, bytes[0] == 2, (1...5).contains(bytes[1]) {
            guard bytes.count >= 21 else { return nil }
            let count = Int(bytes[20])
            let body = 21 + count * 4
            guard count <= 8, bytes.count >= body else { return nil }
            let hosts = (0..<count).map { index -> String in
                let base = 21 + index * 4
                return "\(bytes[base]).\(bytes[base + 1]).\(bytes[base + 2]).\(bytes[base + 3])"
            }.joined(separator: ",")
            let nameBytes = bytes.dropFirst(body)
            let name = String(data: Data(nameBytes), encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName ?? "Nexus"
            return NearbyAdvertisement(
                id: uuid(bytes, start: 2),
                name: name,
                platform: platformName(bytes[1]),
                hosts: hosts,
                listenPort: UInt16(bytes[18]) << 8 | UInt16(bytes[19])
            )
        }
        let idStart: Int
        if bytes.count >= 19, bytes[0] == 0x58, bytes[1] == 0x4E {
            idStart = 3
        } else if bytes.count >= 17 {
            idStart = 1
        } else {
            return nil
        }
        guard bytes.count >= idStart + 16 else { return nil }
        let nameBytes = bytes.dropFirst(idStart + 16)
        let name = String(data: Data(nameBytes), encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName ?? "Nexus"
        return NearbyAdvertisement(id: uuid(bytes, start: idStart), name: name, platform: platformName(bytes[idStart - 1]), hosts: "", listenPort: 0)
    }

    private static func nexusManufacturer(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        return bytes.count >= 2 && bytes[0] == 0x58 && bytes[1] == 0x4E
    }

    private static func uuid(_ bytes: [UInt8], start: Int) -> UUID {
        UUID(uuid: (
            bytes[start], bytes[start + 1], bytes[start + 2], bytes[start + 3],
            bytes[start + 4], bytes[start + 5], bytes[start + 6], bytes[start + 7],
            bytes[start + 8], bytes[start + 9], bytes[start + 10], bytes[start + 11],
            bytes[start + 12], bytes[start + 13], bytes[start + 14], bytes[start + 15]
        ))
    }

    private static func ipv4Addresses() -> [Data] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var primary: [Data] = []
        var extra: [Data] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let item = cursor {
            let name = String(cString: item.pointee.ifa_name)
            let flags = Int32(item.pointee.ifa_flags)
            if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = item.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) {
                let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                    var ip = pointer.pointee.sin_addr
                    return withUnsafeBytes(of: &ip) { Data($0) }
                }
                if publishAddress(name, bytes) {
                    if name == "en0" {
                        primary.append(bytes)
                    } else {
                        extra.append(bytes)
                    }
                }
            }
            cursor = item.pointee.ifa_next
        }
        return Array((primary + extra).prefix(8))
    }

    private static func publishAddress(_ name: String, _ bytes: Data) -> Bool {
        guard bytes.count == 4, routable(bytes), !junkInterface(name) else { return false }
        if meshName(name) { return true }
        if overlay(bytes) && (anonymousTunnel(name) || name.lowercased().contains("nordlynx") || ordinaryNic(name)) { return true }
        if anonymousTunnel(name) || exitVpn(name) { return false }
        return ordinaryNic(name) && privateLan(bytes)
    }

    private static func routable(_ bytes: Data) -> Bool {
        let a = bytes[0]
        let b = bytes[1]
        if a == 0 || a == 127 || a >= 224 { return false }
        if a == 169 && b == 254 { return false }
        return !(a == 198 && (b == 18 || b == 19))
    }

    private static func overlay(_ bytes: Data) -> Bool {
        let a = bytes[0]
        let b = bytes[1]
        if a == 100 && (64...127).contains(b) { return true }
        return a == 25 || a == 26 || a == 7 || a == 9
    }

    private static func privateLan(_ bytes: Data) -> Bool {
        let a = bytes[0]
        let b = bytes[1]
        if a == 10 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        return a == 192 && b == 168
    }

    private static func junkInterface(_ name: String) -> Bool {
        let name = name.lowercased()
        if name == "lo" || (name.hasPrefix("lo") && name.dropFirst(2).first?.isNumber == true) { return true }
        if name == "ap" || (name.hasPrefix("ap") && name.dropFirst(2).first?.isNumber == true) { return true }
        let skip = ["awdl", "llw", "ipsec", "pdp_ip", "bridge", "gif", "stf", "vmnet", "anpi", "pktap"]
        if skip.contains(where: { name.hasPrefix($0) }) { return true }
        let junk = ["docker", "hyper-v", "wsl", "vethernet", "vbox", "vmware"]
        return junk.contains { name.contains($0) }
    }

    private static func meshName(_ name: String) -> Bool {
        let name = name.lowercased()
        let mesh = ["tailscale", "headscale", "zerotier", "wireguard", "netbird", "hamachi", "radmin", "teamviewer", "easytier", "netmaker", "nebula", "tinc", "n2n", "freelan"]
        if mesh.contains(where: { name.contains($0) }) { return true }
        if name.hasPrefix("wg") && name.dropFirst(2).allSatisfy(\.isNumber) { return true }
        let rest = name.dropFirst(2)
        return name.hasPrefix("zt") && !rest.isEmpty && rest.allSatisfy(\.isHexDigit)
    }

    private static func anonymousTunnel(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.contains("utun") || name.contains("wintun") || name.contains("tun") || name.contains("tap")
    }

    private static func exitVpn(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.contains("nordlynx") || name.contains("cloudflare") || name.contains("twingate") || name.contains("warp")
    }

    private static func ordinaryNic(_ name: String) -> Bool {
        !junkInterface(name) && !anonymousTunnel(name) && !meshName(name) && !exitVpn(name)
    }

    private static func platformName(_ code: UInt8) -> String {
        switch code {
        case 1: return "macos"
        case 2: return "windows"
        case 3: return "linux"
        case 4: return "ios"
        case 5: return "android"
        default: return "macos"
        }
    }
}

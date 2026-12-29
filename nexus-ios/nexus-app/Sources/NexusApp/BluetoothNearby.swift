import CoreBluetooth
import Darwin
import Foundation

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
    /// For a computer linked to this iPhone (it reads its notifications over ANCS): it writes its info here, and
    /// Find device rings it with notifications here. iOS keeps the computer's own Nexus service from an old table
    /// (Windows and Ubuntu on one PC share an adapter and key, not a table): reading or writing it failed.
    static let link = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757304")
    /// A Find packet in notifications: "F", the piece, the count, then the bytes.
    static let linkFindMark: UInt8 = 0x46
    /// A computer's write is good for this long: it writes every 20 seconds while linked.
    static let linkFreshSeconds: TimeInterval = 60

    weak var direct: DirectClient?
    private var wake: (peripheral: CBPeripheral, service: CBUUID, request: DirectRequest, token: UUID, done: (Bool) -> Void)?
    private var directWait: (request: DirectRequest, windows: Bool, done: (Bool) -> Void, token: UUID, deadline: Date)?
    private var wakeServiceRetries = 0
    private var pairer: DirectPairingCentral?

    func requestPair(_ id: UUID, core: NexusClient, refresh: Bool = false, done: @escaping (Bool, UUID?) -> Void) {
        queue.async { [weak self] in
            guard let self, let central = self.central, central.state == .poweredOn,
                  let peripheral = self.peripheralOf[id], self.pairer == nil, self.wake == nil else {
                DispatchQueue.main.async { done(false, nil) }
                return
            }
            self.reading[peripheral.identifier] = nil
            self.infoReads[peripheral.identifier] = nil
            let helper = DirectPairingCentral(core: core, central: central, peripheral: peripheral,
                                              expected: id, queue: self.queue, refresh: refresh) { [weak self] ok, peer in
                guard let self else { DispatchQueue.main.async { done(ok, peer) }; return }
                self.pairer = nil
                if let peer, ok { self.peripheralOf[peer] = peripheral }
                self.seen[peripheral.identifier] = nil
                self.reading[peripheral.identifier] = nil
                self.infoReads[peripheral.identifier] = nil
                peripheral.delegate = self
                DispatchQueue.main.async { done(ok, peer) }
            }
            self.pairer = helper
            helper.start()
        }
    }

    func requestDirect(_ request: DirectRequest, windows: Bool, done: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self, let central = self.central, central.state == .poweredOn, self.wake == nil else {
                DispatchQueue.main.async { done(false) }
                return
            }
            if let old = self.directWait {
                self.directWait = nil
                DispatchQueue.main.async { old.done(false) }
            }
            if let peripheral = self.peripheralOf[request.peer] {
                self.beginWake(request, windows: windows, peripheral: peripheral, central: central, done: done)
                return
            }
            // A computer that has not yet answered its Info read has no
            // peripheral object. Wait for the read instead of failing at once.
            let token = UUID()
            self.directWait = (request, windows, done, token, Date().addingTimeInterval(25))
            central.stopScan()
            self.scan(central)
            self.waitForDirect(token)
        }
    }

    private func waitForDirect(_ token: UUID) {
        guard let pending = directWait, pending.token == token else { return }
        if let peripheral = peripheralOf[pending.request.peer], wake == nil {
            directWait = nil
            if let central { beginWake(pending.request, windows: pending.windows, peripheral: peripheral, central: central, done: pending.done) }
            return
        }
        if Date() >= pending.deadline {
            directWait = nil
            DispatchQueue.main.async { pending.done(false) }
            return
        }
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.waitForDirect(token) }
    }

    private func beginWake(_ request: DirectRequest, windows: Bool, peripheral: CBPeripheral, central: CBCentralManager, done: @escaping (Bool) -> Void) {
        let token = UUID()
        let service = windows ? Self.service : DirectClient.service
        wake = (peripheral, service, request, token, done)
        wakeServiceRetries = 0
        reading[peripheral.identifier] = nil
        peripheral.delegate = self
        if peripheral.state == .connected {
            peripheral.discoverServices([service])
            watchWakeDiscovery(peripheral, token: token)
        } else { central.connect(peripheral) }
        queue.asyncAfter(deadline: .now() + 35) { [weak self] in
            if self?.wake?.token == token { self?.finishWake(false) }
        }
    }

    private func watchWakeDiscovery(_ peripheral: CBPeripheral, token: UUID) {
        queue.asyncAfter(deadline: .now() + 2.5) { [weak self, weak peripheral] in
            guard let self, let peripheral, let wake = self.wake, wake.token == token,
                  wake.peripheral === peripheral else { return }
            if Self.services(of: peripheral).contains(where: { $0.uuid == wake.service }) { return }
            if !self.retryWake(peripheral) { self.finishWake(false) }
        }
    }

    private func retryWake(_ peripheral: CBPeripheral) -> Bool {
        guard let wake, wake.peripheral === peripheral, wakeServiceRetries < 14 else { return false }
        wakeServiceRetries += 1
        queue.asyncAfter(deadline: .now() + 0.35) { [weak self, weak peripheral] in
            guard let self, let peripheral, self.wake?.peripheral === peripheral else { return }
            self.central?.cancelPeripheralConnection(peripheral)
            self.queue.asyncAfter(deadline: .now() + 0.35) { [weak self, weak peripheral] in
                guard let self, let peripheral, self.wake?.peripheral === peripheral else { return }
                self.central?.connect(peripheral)
            }
        }
        return true
    }

    private func finishWake(_ ok: Bool) {
        guard let wake else { return }
        self.wake = nil
        wakeServiceRetries = 0
        wake.request.cancel()
        central?.cancelPeripheralConnection(wake.peripheral)
        DispatchQueue.main.async { wake.done(ok) }
    }

    var onNearby: ((NearbyAdvertisement) -> Void)?
    var onFind: ((Data) -> Void)?
    var onDesktopLink: ((UUID) -> Void)?

    private let queue = DispatchQueue(label: "nexus.bluetooth")
    private var central: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    /// The rotating id from the core, advertised instead of the device id, and the way back from a sighted
    /// id to a trusted device. Without them the advertisement carries a random id for this launch.
    var presence: (() -> UUID?)?
    var resolve: ((UUID) -> UUID)?
    private var advertisedId = UUID()
    private var rotation: DispatchSourceTimer?
    private var linked: DispatchSourceTimer?
    private var deviceName = "Nexus"
    private var listenPort: UInt16 = 0
    private var seen: [UUID: CBPeripheral] = [:]
    private var peripheralOf: [UUID: CBPeripheral] = [:]
    private var nexusOf: [UUID: UUID] = [:]
    private var pending: [UUID: Data] = [:]
    private var findParts: [UUID: Data] = [:]
    private var advertisedFallback = false
    private var scanning = false
    private var infoAt: [UUID: Date] = [:]
    private var infoFailed: [UUID: Date] = [:]
    /// The read under way for each peripheral, so a read that hung can be given up.
    private var reading: [UUID: UUID] = [:]
    /// Linked devices found to have no Nexus service (a watch, a keyboard), left alone for a while.
    private var notNexus: [UUID: Date] = [:]
    /// Info reads still out on a link, one per Nexus service the device lists; nil once the read is settled.
    private var infoReads: [UUID: Int] = [:]
    /// When a device last gave no info. Before, a failed read was tried again on the next advertisement: a
    /// Windows PC with a dead service was connected to several times a second.
    private var readFailedAt: [UUID: Date] = [:]
    static let readFailedSeconds: TimeInterval = 10
    /// Every LE device has GAP. A computer that linked to this iPhone as a central (for ANCS) is not listed under
    /// the Nexus service: iOS never looked its services up, so it was never read and never showed BLE.
    static let gap = CBUUID(string: "1800")
    /// How long a read of a device's info may take, link included (the Mac uses the same).
    static let readLinkSeconds: TimeInterval = 10
    private var linkCharacteristic: CBMutableCharacteristic?
    /// The computer behind each device id that wrote its info over a link, and when.
    private var linkedCentral: [UUID: (central: CBCentral, at: Date)] = [:]
    /// Notifications that did not fit while iOS's queue was full.
    private var outbox: [(piece: Data, central: CBCentral, quiet: Bool)] = []
    private var quietWrites: [UUID: (packet: Data, expires: Date)] = [:]
    private var writingQuiet = Set<UUID>()

    func sendQuiet(device: UUID, packet: Data) {
        queue.async { [weak self] in
            guard let self else { return }
            self.quietWrites[device] = nil
            if self.ringLinked(device: device, packet: packet) { return }
            // The phone can also be the central if it has seen the computer advertise.
            guard let peripheral = self.peripheralOf[device], let central = self.central,
                  central.state == .poweredOn, self.pending[device] == nil,
                  self.wake?.peripheral !== peripheral else { return }
            self.quietWrites[device] = (packet, Date().addingTimeInterval(60))
            if self.writingQuiet.contains(peripheral.identifier) { return }
            if peripheral.state == .connected {
                peripheral.discoverServices([Self.service])
            } else if peripheral.state == .disconnected {
                self.read(peripheral, central)
            }
        }
    }

    func clearQuiet() {
        queue.async { [weak self] in
            self?.quietWrites.removeAll()
            self?.outbox.removeAll { $0.quiet }
        }
    }

    func ring(device: UUID, packet: Data) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.ringLinked(device: device, packet: packet) {
                return
            }
            self.pending[device] = packet
            if let peripheral = self.peripheralOf[device], let central = self.central {
                if self.writingQuiet.contains(peripheral.identifier) { return }
                peripheral.delegate = self
                if peripheral.state == .connected {
                    peripheral.discoverServices([Self.service])
                } else {
                    central.connect(peripheral)
                }
                return
            }
            self.seen.removeAll()
            guard let central = self.central, central.state == .poweredOn, self.scanning else { return }
            central.stopScan()
            self.scan(central)
        }
    }

    func start(name: String, listenPort: UInt16) {
        deviceName = name
        self.listenPort = listenPort
        scanning = true
        queue.async { [weak self] in
            guard let self else { return }
            self.central = CBCentralManager(delegate: self, queue: self.queue)
            self.peripheralManager = CBPeripheralManager(delegate: self, queue: self.queue)
        }
    }

    /// Backgrounding used to resume into every nearby radio packet on the main thread, so scanning stops.
    /// Advertising goes on: iOS moves the service into its background overflow area, which a Mac or
    /// another iPhone scanning for it still sees, and a Find device write then wakes this app.
    func pause() {
        queue.async { [weak self] in
            guard let self else { return }
            self.scanning = false
            self.central?.stopScan()
        }
    }

    func resume() {
        queue.async { [weak self] in
            guard let self else { return }
            self.scanning = true
            self.infoFailed.removeAll()
            self.seen.removeAll()
            self.publish()
            guard let central = self.central, central.state == .poweredOn else { return }
            central.stopScan()
            self.scan(central)
        }
    }

    /// The core draws a new id every 15 minutes and on another network. Advertise it once it changes.
    private func watchRotation() {
        guard rotation == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in
            guard let self, let next = self.presence?(), next != self.advertisedId else { return }
            self.publish()
        }
        timer.resume()
        rotation = timer
    }

    func rename(_ name: String) {
        queue.async { [weak self] in
            self?.deviceName = name
            self?.publish()
        }
    }

    func updateListenPort(_ port: UInt16) {
        guard port != 0 else { return }
        queue.async { [weak self] in
            self?.listenPort = port
            self?.publish()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn { pairer?.connectionLost() }
        guard central.state == .poweredOn, scanning else { return }
        scan(central)
    }

    private func scan(_ central: CBCentralManager) {
        central.scanForPeripherals(
            withServices: [Self.service],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        readLinked(central)
        watchLinked()
    }

    /// A computer this iPhone is already linked to (a Linux or Windows PC that reads its notifications over
    /// ANCS) never shows up in the scan: iOS reports only devices it is not linked to. Those are asked for
    /// directly and read like the rest.
    private func readLinked(_ central: CBCentralManager) {
        notNexus = notNexus.filter { Date().timeIntervalSince($0.value) < 300 }
        for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.service, Self.gap]) {
            guard seen[peripheral.identifier] == nil, notNexus[peripheral.identifier] == nil, !readFailedRecently(peripheral.identifier) else { continue }
            if let known = nexusOf[peripheral.identifier], pending[known] == nil, !infoDue(known) {
                continue
            }
            read(peripheral, central)
        }
    }

    private func watchLinked() {
        guard linked == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 20, repeating: 20)
        timer.setEventHandler { [weak self] in
            guard let self, self.scanning, let central = self.central, central.state == .poweredOn else { return }
            self.readLinked(central)
        }
        timer.resume()
        linked = timer
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else {
            DispatchQueue.main.async { [weak direct] in direct?.radioUnavailable() }
            return
        }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard pairer?.peripheral !== peripheral, wake?.peripheral !== peripheral else { return }
        let fallback = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, Self.nexusManufacturer(data), let sighting = resolvedSighting(from: data, fallbackName: fallback) {
            if sighting.hosts.isEmpty && sighting.platform == "android" {
            }
            remember(peripheral, nexus: sighting.id)
            handleAdvertisement(sighting, from: peripheral.identifier) { read(peripheral, central) }
            if pending[sighting.id] != nil, reading[peripheral.identifier] == nil {
                peripheral.delegate = self
                central.connect(peripheral)
            }
            return
        }
        guard seen[peripheral.identifier] == nil, !readFailedRecently(peripheral.identifier) else { return }
        // A Mac, a Windows PC, or a Linux PC advertises only the service. It is read every 20 seconds, not on
        // every advertisement: with duplicates on, a link to it was open nearly all the time.
        if let known = nexusOf[peripheral.identifier], pending[known] == nil, !infoDue(known) {
            return
        }
        read(peripheral, central)
    }

    func handleAdvertisement(_ sighting: NearbyAdvertisement, from identifier: UUID, readInfo: () -> Void) {
        if sighting.hosts.isEmpty {
            // `remember` puts even the first compact Android advertisement in `seen`.
            // Only `reading` tells us whether we already requested the full info.
            if reading[identifier] == nil, !readFailedRecently(identifier), infoDue(sighting.id) {
                readInfo()
            }
        } else {
            infoAt[sighting.id] = Date()
            onNearby?(sighting)
        }
    }

    /// Connects to read the device's info. A connect never times out, and a link that dropped or hung kept the
    /// device in `seen`: it was never read again (a Linux PC lost BLE on the iPhone). After `readLinkSeconds`
    /// the read is given up.
    private func read(_ peripheral: CBPeripheral, _ central: CBCentralManager) {
        guard reading[peripheral.identifier] == nil, !writingQuiet.contains(peripheral.identifier),
              pairer?.peripheral !== peripheral, wake?.peripheral !== peripheral else { return }
        seen[peripheral.identifier] = peripheral
        peripheral.delegate = self
        let attempt = UUID()
        reading[peripheral.identifier] = attempt
        central.connect(peripheral)
        queue.asyncAfter(deadline: .now() + Self.readLinkSeconds) { [weak self] in
            guard let self, self.reading[peripheral.identifier] == attempt else { return }
            if let known = self.nexusOf[peripheral.identifier], self.pending[known] != nil { return }
            self.reading[peripheral.identifier] = nil
            self.infoReads[peripheral.identifier] = nil
            self.readFailedAt[peripheral.identifier] = Date()
            if let known = self.nexusOf[peripheral.identifier] {
                self.infoFailed[known] = Date()
            }
            self.central?.cancelPeripheralConnection(peripheral)
            self.seen[peripheral.identifier] = nil
        }
    }

    /// The link dropped: the device can be read again.
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if let pairer, pairer.peripheral === peripheral {
            pairer.connectionLost()
            return
        }
        writingQuiet.remove(peripheral.identifier)
        reading[peripheral.identifier] = nil
        infoReads[peripheral.identifier] = nil
        seen[peripheral.identifier] = nil
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if let pairer, pairer.peripheral === peripheral {
            pairer.connected()
            return
        }
        if let wake, wake.peripheral === peripheral {
            peripheral.discoverServices([wake.service])
            watchWakeDiscovery(peripheral, token: wake.token)
            return
        }
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if let wake, wake.peripheral === peripheral {
            if !retryWake(peripheral) { finishWake(false) }
            return
        }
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

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let wake, wake.peripheral === peripheral {
            guard let service = Self.services(of: peripheral).first(where: { $0.uuid == wake.service }) else {
                if !retryWake(peripheral) { finishWake(false) }
                return
            }
            peripheral.discoverCharacteristics([DirectClient.exchange], for: service)
            return
        }
        // A device can list the service twice (Windows kept an old copy after publishing again): each is tried.
        let services = Self.services(of: peripheral).filter { $0.uuid == Self.service }
        guard !services.isEmpty else {
            // No Nexus service: let go, or the device stays marked as being read.
            reading[peripheral.identifier] = nil
            if error == nil, nexusOf[peripheral.identifier] == nil {
                notNexus[peripheral.identifier] = Date()
            }
            central?.cancelPeripheralConnection(peripheral)
            seen[peripheral.identifier] = nil
            return
        }
        infoReads[peripheral.identifier] = 0
        for service in services {
            peripheral.discoverCharacteristics([Self.info, Self.find], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let wake, wake.peripheral === peripheral {
            guard let characteristic = Self.characteristics(of: service).first(where: { $0.uuid == DirectClient.exchange }) else { finishWake(false); return }
            peripheral.readValue(for: characteristic)
            return
        }
        if let nexus = nexusOf[peripheral.identifier], let packet = pending[nexus], let find = Self.characteristics(of: service).first(where: { $0.uuid == Self.find }) {
            peripheral.writeValue(packet, for: find, type: .withResponse)
        }
        if let characteristic = Self.characteristics(of: service).first(where: { $0.uuid == Self.info }), let reads = infoReads[peripheral.identifier] {
            infoReads[peripheral.identifier] = reads + 1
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
                    queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        if self?.wake?.token == wake.token { peripheral.readValue(for: characteristic) }
                    }
                }
            } catch { finishWake(false) }
            return
        }
        guard characteristic.uuid == Self.info else { return }
        // A late answer from a second copy of the service, after the read was settled.
        guard let reads = infoReads[peripheral.identifier] else { return }
        if error == nil, let data = characteristic.value, let sighting = resolvedSighting(from: data, fallbackName: peripheral.name) {
            reading[peripheral.identifier] = nil
            infoReads[peripheral.identifier] = nil
            readFailedAt[peripheral.identifier] = nil
            remember(peripheral, nexus: sighting.id)
            infoAt[sighting.id] = Date()
            infoFailed[sighting.id] = nil
            onNearby?(sighting)
            if let packet = pending[sighting.id], let service = characteristic.service, let find = Self.characteristics(of: service).first(where: { $0.uuid == Self.find }) {
                peripheral.writeValue(packet, for: find, type: .withResponse)
                return
            }
            if let quiet = quietWrites.removeValue(forKey: sighting.id), quiet.expires > Date(),
               let service = characteristic.service,
               let find = Self.characteristics(of: service).first(where: { $0.uuid == Self.find }) {
                writingQuiet.insert(peripheral.identifier)
                peripheral.writeValue(quiet.packet, for: find, type: .withResponse)
                return
            }
        } else if reads > 1 {
            // Another copy of the service may still answer.
            infoReads[peripheral.identifier] = reads - 1
            return
        } else {
            reading[peripheral.identifier] = nil
            infoReads[peripheral.identifier] = nil
            readFailedAt[peripheral.identifier] = Date()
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
        if writingQuiet.remove(peripheral.identifier) != nil {
            if let packet = pending[nexus] {
                peripheral.writeValue(packet, for: characteristic, type: .withResponse)
                return
            }
        } else if error == nil {
            pending[nexus] = nil
        }
        if let quiet = quietWrites.removeValue(forKey: nexus), quiet.expires > Date(), error == nil {
            writingQuiet.insert(peripheral.identifier)
            peripheral.writeValue(quiet.packet, for: characteristic, type: .withResponse)
            return
        }
        central?.cancelPeripheralConnection(peripheral)
        seen[peripheral.identifier] = nil
    }

    /// Anyone in range can write the Find characteristic before any pairing, and the core checks a packet only
    /// once it is whole. So nothing here grows past one packet per central or past a few centrals: before, an
    /// offset far past the packet, or a stream of new centrals, grew `findParts` without end.
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        if requests.first?.characteristic.uuid == DirectClient.exchange, let direct {
            DispatchQueue.main.async { direct.peripheralManager(peripheral, didReceiveWrite: requests) }
            return
        }
        // iOS takes one answer for the whole batch, given with its first request.
        guard let first = requests.first else { return }
        if first.characteristic.uuid == Self.link {
            peripheral.respond(to: first, withResult: linkWrite(requests) ? .success : .invalidAttributeValueLength)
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
        for packet in whole {
            DispatchQueue.main.async { self.onFind?(packet) }
        }
    }

    /// A linked computer's info: the same bytes its info characteristic gives. A long write comes as one batch.
    private func linkWrite(_ requests: [CBATTRequest]) -> Bool {
        var data = Data()
        for request in requests.sorted(by: { $0.offset < $1.offset }) {
            guard request.characteristic.uuid == Self.link, request.offset == data.count, let value = request.value else { return false }
            data.append(value)
            guard data.count <= 512 else { return false }
        }
        guard let central = requests.first?.central, let sighting = resolvedSighting(from: data, fallbackName: nil), !sighting.hosts.isEmpty || sighting.listenPort != 0 else {
            return false
        }
        linkedCentral[sighting.id] = (central, Date())
        infoAt[sighting.id] = Date()
        infoFailed[sighting.id] = nil
        onNearby?(sighting)
        if sighting.platform == "windows" || sighting.platform == "linux" {
            onDesktopLink?(sighting.id)
        }
        return true
    }

    /// Rings a linked computer with notifications on the link characteristic it subscribed to. False when it
    /// is not linked, has not written lately, or is not subscribed: then the old way is taken.
    private func ringLinked(device: UUID, packet: Data) -> Bool {
        guard let peripheralManager, let link = linkCharacteristic, let linked = linkedCentral[device],
              Date().timeIntervalSince(linked.at) < Self.linkFreshSeconds,
              // iOS's own list: updateValue for a central not subscribed to this very characteristic (the one
              // before the last publish) raises an exception.
              let central = link.subscribedCentrals?.first(where: { $0.identifier == linked.central.identifier }) else { return false }
        let packet = Data(packet)
        let quiet = packet.starts(with: DesktopQuietPacket.marker)
        if quiet {
            outbox.removeAll { $0.quiet && $0.central.identifier == central.identifier }
        }
        let room = max(central.maximumUpdateValueLength - 3, 17)
        let count = (packet.count + room - 1) / room
        guard count > 0, count < 256 else { return false }
        for index in 0..<count {
            var piece = Data([Self.linkFindMark, UInt8(index), UInt8(count)])
            piece.append(packet[(index * room)..<min(packet.count, (index + 1) * room)])
            outbox.append((piece, central, quiet))
        }
        sendOutbox(peripheralManager, link)
        return true
    }

    private func sendOutbox(_ manager: CBPeripheralManager, _ link: CBMutableCharacteristic) {
        while let (piece, central, _) = outbox.first {
            guard link.subscribedCentrals?.contains(where: { $0.identifier == central.identifier }) == true else {
                outbox.removeFirst()
                continue
            }
            guard manager.updateValue(piece, for: link, onSubscribedCentrals: [central]) else { return }
            outbox.removeFirst()
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard let link = linkCharacteristic else { return }
        sendOutbox(peripheral, link)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.link else { return }
        for (id, link) in linkedCentral where link.central.identifier == central.identifier {
            onDesktopLink?(id)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.link else { return }
        outbox.removeAll { $0.1.identifier == central.identifier }
    }

    /// A dead copy of a computer's service (from iOS's old table of it) held an object that is not a
    /// characteristic: reading the list as [CBCharacteristic] stopped the app when Find device rang that computer.
    /// The list is read as it is, and only real characteristics are taken. Services the same way.
    private static func characteristics(of service: CBService) -> [CBCharacteristic] {
        guard let list = service.characteristics as NSArray? else { return [] }
        return list.compactMap { $0 as? CBCharacteristic }
    }

    private static func services(of peripheral: CBPeripheral) -> [CBService] {
        guard let list = peripheral.services as NSArray? else { return [] }
        return list.compactMap { $0 as? CBService }
    }

    private func readFailedRecently(_ identifier: UUID) -> Bool {
        guard let failed = readFailedAt[identifier] else { return false }
        return Date().timeIntervalSince(failed) < Self.readFailedSeconds
    }

    private func infoDue(_ id: UUID) -> Bool {
        if let failed = infoFailed[id], Date().timeIntervalSince(failed) < 5 { return false }
        guard let known = infoAt[id] else { return true }
        return Date().timeIntervalSince(known) >= 20
    }

    private func remember(_ peripheral: CBPeripheral, nexus: UUID) {
        peripheralOf[nexus] = peripheral
        nexusOf[peripheral.identifier] = nexus
        seen[peripheral.identifier] = peripheral
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard request.characteristic.uuid == DirectClient.exchange, let direct else {
            peripheral.respond(to: request, withResult: .requestNotSupported)
            return
        }
        DispatchQueue.main.async { direct.peripheralManager(peripheral, didReceiveRead: request) }
    }

    private func publish() {
        guard let peripheralManager, peripheralManager.state == .poweredOn else { return }
        advertisedFallback = false
        peripheralManager.stopAdvertising()
        peripheralManager.removeAllServices()
        if let next = presence?() {
            advertisedId = next
        }
        watchRotation()
        let payload = presencePayload()
        let characteristic = CBMutableCharacteristic(type: Self.info, properties: [.read], value: payload, permissions: [.readable])
        let service = CBMutableService(type: Self.service, primary: true)
        let find = CBMutableCharacteristic(type: Self.find, properties: [.write], value: nil, permissions: [.writeable])
        let link = CBMutableCharacteristic(type: Self.link, properties: [.write, .notify], value: nil, permissions: [.writeable])
        linkCharacteristic = link
        // Removing the service ends every subscription; a linked computer subscribes again on its next write.
        outbox.removeAll()
        service.characteristics = [characteristic, find, link]
        peripheralManager.add(service)
        direct?.addService(to: peripheralManager)
        var manufacturer = Data([0x58, 0x4E])
        manufacturer.append(payload)
        peripheralManager.startAdvertising([
            CBAdvertisementDataManufacturerDataKey: manufacturer,
            CBAdvertisementDataServiceUUIDsKey: [Self.service],
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard error != nil, !advertisedFallback else { return }
        advertisedFallback = true
        guard let peripheralManager else { return }
        peripheralManager.stopAdvertising()
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.service],
            CBAdvertisementDataLocalNameKey: deviceName,
        ])
    }

    private func presencePayload() -> Data {
        let addresses = Self.ipv4Addresses()
        var payload = Data([2, 4])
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

    static func parse(_ data: Data, fallbackName: String?) -> NearbyAdvertisement? {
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

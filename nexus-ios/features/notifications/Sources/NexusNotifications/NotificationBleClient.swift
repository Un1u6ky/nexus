import CoreBluetooth
import CryptoKit
import Foundation

/// CoreBluetooth wakes both devices for Android quiet state and iPad for notifications.
@MainActor
final class NotificationBleClient: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    static let restorationID = "local.nexus.notifications.central"
    private static let notifications = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757305")
    private static let maxPacket = 16_384 + 36

    var presence: () -> UUID? = { nil }
    var resolve: (UUID) -> UUID = { $0 }
    var key: (UUID, Data) -> Data? = { _, _ in nil }
    var onMessage: (UUID, String) -> Void = { _, _ in }
    var onConnected: (Int) -> Void = { _ in }
    var quietState: () -> QuietState? = { nil }
    // iPhone subscribes only to quiet state. Older Android servers ignore this hello.
    var quietOnly = false

    private final class Link {
        let peripheral: CBPeripheral
        var peer: UUID?
        var secret: Data?
        var context: Data?
        var authenticated = false
        var sequence: UInt64 = 0
        var sent: UInt64 = 0
        var channel: CBCharacteristic?
        var packet = Data()
        var expected = 0
        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }
    }

    private var central: CBCentralManager?
    private var trusted = Set<UUID>()
    private var links: [UUID: Link] = [:]
    private var ignored: [UUID: Date] = [:]
    private static let knownKey = "Nexus.verifiedBluetoothPeripherals"
    private var known: [UUID: UUID] = [:] {
        didSet {
            guard oldValue != known else { return }
            if let data = try? JSONEncoder().encode(known) {
                UserDefaults.standard.set(data, forKey: Self.knownKey)
            }
        }
    }

    func start(trusted: Set<UUID>) {
        self.trusted = trusted
        if let data = UserDefaults.standard.data(forKey: Self.knownKey),
           let saved = try? JSONDecoder().decode([UUID: UUID].self, from: data) {
            known = BlePeerCache.retained(saved, trusted: trusted)
        }
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restorationID])
    }

    func updateTrusted(_ ids: Set<UUID>) {
        guard trusted != ids else { return }
        trusted = ids
        known = BlePeerCache.retained(known, trusted: ids)
        for link in Array(links.values) where ids.isEmpty || link.peer.map({ !ids.contains($0) }) == true {
            close(link)
        }
        ignored.removeAll()
        scan()
    }

    func resume() {
        ignored = ignored.filter { $0.value > Date() }
        scan()
    }

    func sendQuiet(_ state: QuietState) {
        for link in links.values where link.authenticated { sendQuiet(state, to: link) }
    }

    private func sendQuiet(_ state: QuietState, to link: Link) {
        guard let peer = link.peer, trusted.contains(peer), let channel = link.channel,
              let secret = link.secret, let context = link.context, key(peer, context) == secret,
              link.sent < Int64.max else { return }
        link.sent += 1
        for write in NotificationBleWire.quietWrites(on: state.on, since: state.since, sequence: link.sent, key: secret) {
            link.peripheral.writeValue(write, for: channel, type: .withResponse)
        }
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        central.stopScan()
        guard !trusted.isEmpty else { return }
        central.scanForPeripherals(withServices: [BluetoothNearby.service])
        for peripheral in central.retrievePeripherals(withIdentifiers: Array(known.keys)) where links[peripheral.identifier] == nil && links.count < 8 {
            guard let peer = known[peripheral.identifier], trusted.contains(peer),
                  !links.values.contains(where: { $0.peer == peer }) else { continue }
            if let until = ignored[peripheral.identifier], until > Date() { continue }
            connect(peripheral, peer: peer)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { scan() }
        else {
            links.removeAll()
            publish()
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        for peripheral in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
            guard let peer = known[peripheral.identifier], trusted.contains(peer),
                  !links.values.contains(where: { $0.peer == peer }) else {
                central.cancelPeripheralConnection(peripheral)
                continue
            }
            let link = Link(peripheral)
            link.peer = peer
            links[peripheral.identifier] = link
            peripheral.delegate = self
            if peripheral.state == .connected {
                peripheral.discoverServices([BluetoothNearby.service])
                expireHandshake(link)
            } else if peripheral.state == .disconnected { requestConnection(peripheral) }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard links[peripheral.identifier] == nil, !trusted.isEmpty else { return }
        if let until = ignored[peripheral.identifier], until > Date() { return }
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           let sighting = BluetoothNearby.parse(data, fallbackName: peripheral.name) {
            guard sighting.platform == "android", trusted.contains(resolve(sighting.id)) else { return }
            // A rotated Android address can advertise while an old connection request still waits.
            let id = resolve(sighting.id)
            for old in Array(links.values) where old.peer == id && old.peripheral.state != .connected { close(old) }
            guard links.count < 8, !links.values.contains(where: { $0.peer == id && $0.authenticated }) else { return }
            connect(peripheral, peer: id)
        } else {
            guard links.count < 8, !trusted.isSubset(of: Set(links.values.filter(\.authenticated).compactMap(\.peer))) else { return }
            connect(peripheral)
        }
    }

    private func connect(_ peripheral: CBPeripheral, peer: UUID? = nil) {
        let link = Link(peripheral)
        link.peer = peer
        links[peripheral.identifier] = link
        peripheral.delegate = self
        if known[peripheral.identifier] == nil { expireHandshake(link) }
        // A system connection or another CBCentralManager's discovery read does not
        // retain a link for this central. Always request our own connection.
        requestConnection(peripheral)
    }

    private func requestConnection(_ peripheral: CBPeripheral) {
        central?.connect(peripheral, options: [CBConnectPeripheralOptionEnableAutoReconnect: true])
    }

    private func expireHandshake(_ link: Link) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak link] in
            guard let self, let link, !link.authenticated,
                  self.links[link.peripheral.identifier] === link else { return }
            self.close(link)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        guard isReconnecting else { disconnected(peripheral); return }
        guard let old = links[peripheral.identifier], let peer = old.peer, trusted.contains(peer),
              known[peripheral.identifier] == peer else {
            links[peripheral.identifier] = nil
            central.cancelPeripheralConnection(peripheral)
            publish()
            return
        }
        // Keep the system's pending connection but require a new authenticated session.
        let next = Link(peripheral)
        next.peer = peer
        links[peripheral.identifier] = next
        publish()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let link = links[peripheral.identifier] else { return }
        expireHandshake(link)
        peripheral.discoverServices([BluetoothNearby.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        disconnected(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        disconnected(peripheral)
    }

    private func disconnected(_ peripheral: CBPeripheral) {
        guard let link = links.removeValue(forKey: peripheral.identifier) else { return }
        publish()
        if let peer = link.peer, trusted.contains(peer) {
            // A pending connection can wake the suspended app when the phone comes back into range.
            // A fresh advertisement for the same trusted phone may replace this pending request.
            if link.authenticated {
                connect(peripheral, peer: peer)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    guard let self, self.trusted.contains(peer), self.links[peripheral.identifier] == nil,
                          self.central?.state == .poweredOn, self.links.count < 8 else { return }
                    self.connect(peripheral, peer: peer)
                }
            }
        } else {
            ignored[peripheral.identifier] = Date().addingTimeInterval(30)
        }
    }

    private func close(_ link: Link) {
        links[link.peripheral.identifier] = nil
        ignored[link.peripheral.identifier] = Date().addingTimeInterval(30)
        central?.cancelPeripheralConnection(link.peripheral)
        publish()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let link = links[peripheral.identifier] else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == BluetoothNearby.service }) else { close(link); return }
        peripheral.discoverCharacteristics([BluetoothNearby.info, Self.notifications], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let link = links[peripheral.identifier] else { return }
        guard error == nil,
              let info = service.characteristics?.first(where: { $0.uuid == BluetoothNearby.info }),
              service.characteristics?.contains(where: { $0.uuid == Self.notifications }) == true else { close(link); return }
        peripheral.readValue(for: info)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier], characteristic.uuid == Self.notifications else { return }
        guard error == nil, characteristic.isNotifying, let id = presence() else { close(link); return }
        var hello = Data([quietOnly ? 7 : 1])
        var bytes = id.uuid
        withUnsafeBytes(of: &bytes) { hello.append(contentsOf: $0) }
        peripheral.writeValue(hello, for: characteristic, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier], characteristic.uuid == Self.notifications else { return }
        if error != nil { close(link) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let link = links[peripheral.identifier] else { return }
        guard error == nil, let value = characteristic.value else { close(link); return }
        if characteristic.uuid == BluetoothNearby.info {
            guard let sighting = BluetoothNearby.parse(value, fallbackName: peripheral.name), sighting.platform == "android",
                  let notify = characteristic.service?.characteristics?.first(where: { $0.uuid == Self.notifications }) else { close(link); return }
            let id = resolve(sighting.id)
            guard trusted.contains(id) else { close(link); return }
            link.peer = id
            for old in Array(links.values) where old !== link && old.peer == id { close(old) }
            if notify.isNotifying {
                // A restored subscription still needs a fresh authenticated session.
                self.peripheral(peripheral, didUpdateNotificationStateFor: notify, error: nil)
            } else {
                peripheral.setNotifyValue(true, for: notify)
            }
            return
        }
        guard characteristic.uuid == Self.notifications, let type = value.first, let peer = link.peer else { return }
        switch type {
        case 2:
            guard value.count == 17 else { close(link); return }
            let context = Data((quietOnly ? "NEXUS-BLE-QUIET-1" : "NEXUS-BLE-NOTIFY-1").utf8) + value.dropFirst()
            guard let secret = key(peer, context), secret.count == 32 else { close(link); return }
            link.secret = secret
            link.context = context
            link.authenticated = false
            link.sequence = 0
            link.sent = 0
            link.packet = Data()
            link.expected = 0
            peripheral.writeValue(Data([3]) + NotificationBleWire.proof(secret, role: quietOnly ? "iphone" : "ipad"), for: characteristic, type: .withResponse)
        case 6:
            guard let secret = link.secret, value.count == 17, Data(value.dropFirst()) == NotificationBleWire.proof(secret, role: "android") else { close(link); return }
            guard !link.authenticated else { return }
            link.authenticated = true
            link.channel = characteristic
            if known[peripheral.identifier] != peer {
                known = BlePeerCache.remember(peripheral.identifier, for: peer, in: known)
            }
            publish()
            if let state = quietState() { sendQuiet(state, to: link) }
        case 4, 5:
            guard link.authenticated else { return }
            guard let secret = link.secret, let context = link.context, key(peer, context) == secret else { close(link); return }
            if type == 4 {
                guard value.count >= 3 else { close(link); return }
                link.expected = Int(value[value.startIndex + 1]) * 256 + Int(value[value.startIndex + 2])
                guard (36...Self.maxPacket).contains(link.expected) else { close(link); return }
                link.packet = Data(value.dropFirst(3))
            } else {
                guard link.expected > 0 else { close(link); return }
                link.packet.append(value.dropFirst())
            }
            guard link.packet.count <= link.expected else { close(link); return }
            if link.packet.count == link.expected {
                let packet = link.packet
                link.packet = Data()
                link.expected = 0
                guard let decoded = NotificationBleWire.open(packet, key: secret), decoded.sequence > link.sequence else { close(link); return }
                link.sequence = decoded.sequence
                onMessage(peer, decoded.json)
            }
        default: break
        }
    }

    private func publish() { onConnected(links.values.filter(\.authenticated).count) }

}

import CoreBluetooth
import CryptoKit
import Foundation

/// The phone advertises the Nexus service. iPad keeps a subscription to its encrypted notification
/// characteristic, allowing CoreBluetooth to wake the app without an Internet connection.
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

    private final class Link {
        let peripheral: CBPeripheral
        var peer: UUID?
        var secret: Data?
        var context: Data?
        var authenticated = false
        var sequence: UInt64 = 0
        var packet = Data()
        var expected = 0
        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }
    }

    private var central: CBCentralManager?
    private var trusted = Set<UUID>()
    private var links: [UUID: Link] = [:]
    private var ignored: [UUID: Date] = [:]

    func start(trusted: Set<UUID>) {
        self.trusted = trusted
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restorationID])
    }

    func updateTrusted(_ ids: Set<UUID>) {
        guard trusted != ids else { return }
        trusted = ids
        for link in Array(links.values) where link.peer.map({ !ids.contains($0) }) == true {
            close(link)
        }
        ignored.removeAll()
        scan()
    }

    func resume() {
        ignored = ignored.filter { $0.value > Date() }
        scan()
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        central.stopScan()
        if !trusted.isEmpty { central.scanForPeripherals(withServices: [BluetoothNearby.service]) }
        for peripheral in central.retrieveConnectedPeripherals(withServices: [BluetoothNearby.service]) where links[peripheral.identifier] == nil && !trusted.isEmpty && links.count < 8 {
            connect(peripheral)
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
            let link = Link(peripheral)
            links[peripheral.identifier] = link
            peripheral.delegate = self
            if peripheral.state == .connected { peripheral.discoverServices([BluetoothNearby.service]) }
            else if peripheral.state == .disconnected { central.connect(peripheral) }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard links[peripheral.identifier] == nil, !trusted.isEmpty, links.count < 8 else { return }
        if let until = ignored[peripheral.identifier], until > Date() { return }
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           let sighting = BluetoothNearby.parse(data, fallbackName: peripheral.name) {
            guard sighting.platform == "android", trusted.contains(resolve(sighting.id)) else { return }
            // A rotated Android address can advertise while an old connection request still waits.
            let id = resolve(sighting.id)
            for old in Array(links.values) where old.peer == id && old.peripheral.state != .connected { close(old) }
            guard !links.values.contains(where: { $0.peer == id && $0.authenticated }) else { return }
            connect(peripheral, peer: id)
        } else {
            connect(peripheral)
        }
    }

    private func connect(_ peripheral: CBPeripheral, peer: UUID? = nil) {
        let link = Link(peripheral)
        link.peer = peer
        links[peripheral.identifier] = link
        peripheral.delegate = self
        if peripheral.state == .connected { peripheral.discoverServices([BluetoothNearby.service]) }
        else { central?.connect(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard links[peripheral.identifier] != nil else { return }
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
        var hello = Data([1])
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
            let context = Data("NEXUS-BLE-NOTIFY-1".utf8) + value.dropFirst()
            guard let secret = key(peer, context), secret.count == 32 else { close(link); return }
            link.secret = secret
            link.context = context
            link.authenticated = false
            link.sequence = 0
            link.packet = Data()
            link.expected = 0
            peripheral.writeValue(Data([3]) + NotificationBleWire.proof(secret, role: "ipad"), for: characteristic, type: .withResponse)
        case 6:
            guard let secret = link.secret, value.count == 17, Data(value.dropFirst()) == NotificationBleWire.proof(secret, role: "android") else { close(link); return }
            link.authenticated = true
            publish()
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

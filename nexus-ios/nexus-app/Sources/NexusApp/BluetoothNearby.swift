import CoreBluetooth
import Darwin
import Foundation

struct NearbyAdvertisement {
    var id: UUID
    var name: String
    var platform: String
    var hosts: String
    var listenPort: UInt16
    var relayPort: UInt16
}

/// Radio only. The characteristic carries an address. File bytes never use this socket.
final class BluetoothNearby: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    static let service = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757301")
    static let info = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757302")

    var onNearby: ((NearbyAdvertisement) -> Void)?

    private var central: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var deviceId = UUID()
    private var deviceName = "Nexus"
    private var listenPort: UInt16 = 0
    private var relayPort: UInt16 = 0
    private var seen: [UUID: CBPeripheral] = [:]
    private var advertisedFallback = false

    func start(id: UUID, name: String, listenPort: UInt16, relayPort: UInt16) {
        deviceId = id
        deviceName = name
        self.listenPort = listenPort
        self.relayPort = relayPort
        central = CBCentralManager(delegate: self, queue: .main)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func rename(_ name: String) {
        deviceName = name
        publish()
    }

    func updateListenPort(_ port: UInt16) {
        guard port != 0 else { return }
        listenPort = port
        publish()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else { return }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let fallback = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            let bytes = [UInt8](data)
            if bytes.count >= 2, bytes[0] == 0x58, bytes[1] == 0x4E, let sighting = Self.parse(data, fallbackName: fallback) {
                onNearby?(sighting)
                return
            }
        }
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard services.contains(Self.service) else { return }
        guard seen[peripheral.identifier] == nil else { return }
        seen[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        seen[peripheral.identifier] = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return }
        peripheral.discoverCharacteristics([Self.info], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.info }) else { return }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let data = characteristic.value, let sighting = Self.parse(data, fallbackName: peripheral.name) {
            onNearby?(sighting)
        }
        central?.cancelPeripheralConnection(peripheral)
        seen[peripheral.identifier] = nil
    }

    private func publish() {
        guard let peripheralManager, peripheralManager.state == .poweredOn else { return }
        peripheralManager.stopAdvertising()
        peripheralManager.removeAllServices()
        let payload = presencePayload()
        let characteristic = CBMutableCharacteristic(type: Self.info, properties: [.read], value: payload, permissions: [.readable])
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [characteristic]
        peripheralManager.add(service)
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
        payload.append(contentsOf: withUnsafeBytes(of: deviceId.uuid) { Array($0) })
        var listen = listenPort.bigEndian
        var relay = relayPort.bigEndian
        payload.append(contentsOf: withUnsafeBytes(of: &listen) { Array($0) })
        payload.append(contentsOf: withUnsafeBytes(of: &relay) { Array($0) })
        payload.append(UInt8(addresses.count))
        for address in addresses {
            payload.append(address)
        }
        payload.append(contentsOf: Data(deviceName.utf8))
        return payload
    }

    private static func parse(_ data: Data, fallbackName: String?) -> NearbyAdvertisement? {
        var bytes = [UInt8](data)
        if bytes.count >= 2, bytes[0] == 0x58, bytes[1] == 0x4E {
            bytes.removeFirst(2)
        }
        if bytes.count >= 23, bytes[0] == 2, (1...5).contains(bytes[1]) {
            let count = Int(bytes[22])
            let body = 23 + count * 4
            if count <= 8, bytes.count >= body {
                let hosts = (0..<count).map { index -> String in
                    let base = 23 + index * 4
                    return "\(bytes[base]).\(bytes[base + 1]).\(bytes[base + 2]).\(bytes[base + 3])"
                }.joined(separator: ",")
                let nameBytes = bytes.dropFirst(body)
                let name = String(data: Data(nameBytes), encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName ?? "Nexus"
                return NearbyAdvertisement(
                    id: uuid(bytes, start: 2),
                    name: name,
                    platform: platformName(bytes[1]),
                    hosts: hosts,
                    listenPort: UInt16(bytes[18]) << 8 | UInt16(bytes[19]),
                    relayPort: UInt16(bytes[20]) << 8 | UInt16(bytes[21])
                )
            }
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
        return NearbyAdvertisement(id: uuid(bytes, start: idStart), name: name, platform: platformName(bytes[idStart - 1]), hosts: "", listenPort: 0, relayPort: 0)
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
            if lanInterface(name), flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = item.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) {
                let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                    var ip = pointer.pointee.sin_addr
                    return withUnsafeBytes(of: &ip) { Data($0) }
                }
                if usableLan(bytes) {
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

    private static func lanInterface(_ name: String) -> Bool {
        let name = name.lowercased()
        if name == "lo" || (name.hasPrefix("lo") && name.dropFirst(2).first?.isNumber == true) { return false }
        if name == "ap" || (name.hasPrefix("ap") && name.dropFirst(2).first?.isNumber == true) { return false }
        let skip = ["awdl", "llw", "utun", "ipsec", "pdp_ip", "bridge", "gif", "stf", "vmnet", "anpi", "pktap"]
        return !skip.contains { name.hasPrefix($0) }
    }

    private static func usableLan(_ bytes: Data) -> Bool {
        guard bytes.count == 4 else { return false }
        let a = bytes[0]
        let b = bytes[1]
        if a == 10 { return true }
        if a == 172, (16...31).contains(b) { return true }
        return a == 192 && b == 168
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

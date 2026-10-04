import CoreBluetooth
import Foundation

/// Radio only. The characteristic carries the device id. File bytes never use this socket.
final class BluetoothNearby: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    static let service = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757301")
    static let info = CBUUID(string: "E7584E58-5553-426C-4500-4E6578757302")

    var onNearby: ((UUID, String, String) -> Void)?

    private var central: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var deviceId = UUID()
    private var deviceName = "Nexus"
    private var seen: [UUID: CBPeripheral] = [:]

    func start(id: UUID, name: String) {
        deviceId = id
        deviceName = name
        central = CBCentralManager(delegate: self, queue: .main)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func rename(_ name: String) {
        deviceName = name
        publish()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else { return }
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, let sighting = Self.parse(data, fallbackName: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name) {
            onNearby?(sighting.id, sighting.name, sighting.platform)
            return
        }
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
            onNearby?(sighting.id, sighting.name, sighting.platform)
        }
        central?.cancelPeripheralConnection(peripheral)
        seen[peripheral.identifier] = nil
    }

    private func publish() {
        guard let peripheralManager, peripheralManager.state == .poweredOn else { return }
        peripheralManager.stopAdvertising()
        peripheralManager.removeAllServices()
        var payload = Data([1])
        payload.append(contentsOf: withUnsafeBytes(of: deviceId.uuid) { Array($0) })
        payload.append(contentsOf: Data(deviceName.utf8))
        let characteristic = CBMutableCharacteristic(type: Self.info, properties: [.read], value: payload, permissions: [.readable])
        let service = CBMutableService(type: Self.service, primary: true)
        service.characteristics = [characteristic]
        peripheralManager.add(service)
        peripheralManager.startAdvertising([
            CBAdvertisementDataLocalNameKey: deviceName,
            CBAdvertisementDataServiceUUIDsKey: [Self.service],
        ])
    }

    private static func parse(_ data: Data, fallbackName: String?) -> (id: UUID, name: String, platform: String)? {
        let bytes = [UInt8](data)
        let idStart: Int
        if bytes.count >= 19, bytes[0] == 0x58, bytes[1] == 0x4E {
            idStart = 3
        } else if bytes.count >= 17 {
            idStart = 1
        } else {
            return nil
        }
        guard bytes.count >= idStart + 16 else { return nil }
        let id = UUID(uuid: (
            bytes[idStart], bytes[idStart + 1], bytes[idStart + 2], bytes[idStart + 3],
            bytes[idStart + 4], bytes[idStart + 5], bytes[idStart + 6], bytes[idStart + 7],
            bytes[idStart + 8], bytes[idStart + 9], bytes[idStart + 10], bytes[idStart + 11],
            bytes[idStart + 12], bytes[idStart + 13], bytes[idStart + 14], bytes[idStart + 15]
        ))
        let nameBytes = bytes.dropFirst(idStart + 16)
        let name = String(data: Data(nameBytes), encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName ?? "Nexus"
        return (id, name, platformName(bytes[idStart - 1]))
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

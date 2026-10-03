import CoreBluetooth
import Foundation

final class BLEDiscovery: NSObject, CBCentralManagerDelegate, CBPeripheralManagerDelegate, CBPeripheralDelegate {
    var onUpdate: (([DiscoveredPeer]) -> Void)?

    private let identity: DeviceIdentity
    private let queue = DispatchQueue(label: "nearbydrop.ble")
    private var central: CBCentralManager!
    private var peripheralManager: CBPeripheralManager!
    private var service: CBMutableService?
    private var infoCharacteristic: CBMutableCharacteristic?
    private var peers: [UUID: DiscoveredPeer] = [:]
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var advertisedFallback = 0
    private let lock = NSLock()

    init(identity: DeviceIdentity) {
        self.identity = identity
        super.init()
        central = CBCentralManager(delegate: self, queue: queue, options: [
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
        peripheralManager = CBPeripheralManager(delegate: self, queue: queue, options: [
            CBPeripheralManagerOptionShowPowerAlertKey: true,
        ])
    }

    func stop() {
        central.stopScan()
        peripheralManager.stopAdvertising()
    }

    func refreshAdvertisement() {
        queue.async {
            self.infoCharacteristic?.value = BLEAdvertisement.encodeInfo(identity: self.identity)
            self.advertise()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: [CBUUID(string: ProtocolConstants.bleServiceUUID)], options: nil)
            ndLog(.discovery, "Bluetooth scan started", verbose: true)
        case .unauthorized:
            ndLog(.error, "Bluetooth permission denied")
        case .poweredOff:
            ndLog(.discovery, "Bluetooth is off")
        default:
            break
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral.state == .poweredOn else {
            if peripheral.state == .unauthorized {
                ndLog(.error, "Bluetooth permission denied")
            }
            return
        }
        let info = CBMutableCharacteristic(
            type: CBUUID(string: ProtocolConstants.bleDeviceInfoUUID),
            properties: [.read],
            value: BLEAdvertisement.encodeInfo(identity: identity),
            permissions: [.readable]
        )
        let service = CBMutableService(type: CBUUID(string: ProtocolConstants.bleServiceUUID), primary: true)
        service.characteristics = [info]
        self.infoCharacteristic = info
        self.service = service
        peripheral.removeAllServices()
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            ndLog(.error, "Bluetooth service failed: \(error.localizedDescription)")
            return
        }
        advertise()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if error != nil, advertisedFallback < 2 {
            advertisedFallback += 1
            advertise()
            return
        }
        if let error {
            ndLog(.error, "Bluetooth advertising failed: \(error.localizedDescription)")
        } else {
            ndLog(.discovery, "Bluetooth advertising started")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let payload = presencePayload(in: advertisementData)
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        if let payload, let presence = BLEAdvertisement.decodePresence(payload) {
            guard presence.deviceId != identity.deviceId else { return }
            let peer = DiscoveredPeer(
                deviceId: presence.deviceId,
                deviceName: localName ?? "Nearby device",
                platform: .windows,
                protocolVersion: Int(presence.version),
                publicKeyX963: Data(),
                capabilities: CapabilityBits.unpack(presence.capabilityBits),
                transports: [.bluetooth],
                rssi: RSSI.intValue,
                lastSeen: Date()
            )
            store(peer)
        }
        guard peripherals[peripheral.identifier] == nil else { return }
        peripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: ProtocolConstants.bleServiceUUID)])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: ProtocolConstants.bleServiceUUID) }) else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: ProtocolConstants.bleDeviceInfoUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == CBUUID(string: ProtocolConstants.bleDeviceInfoUUID) }) else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        defer { central.cancelPeripheralConnection(peripheral) }
        guard let value = characteristic.value, var peer = BLEAdvertisement.decodeInfo(value) else { return }
        guard peer.deviceId != identity.deviceId else { return }
        peer.transports = [.bluetooth]
        peer.lastSeen = Date()
        store(peer)
    }

    private func advertise() {
        guard peripheralManager.state == .poweredOn else { return }
        peripheralManager.stopAdvertising()
        let serviceUUID = CBUUID(string: ProtocolConstants.bleServiceUUID)
        let payload = BLEAdvertisement.encodePresence(
            deviceId: identity.deviceId,
            capabilityBits: CapabilityBits.pack(identity.capabilities)
        )
        // CoreBluetooth serializes this dictionary with -[NSString UTF8String].
        // A Swift [String: Any] crosses as _SwiftDeferredNSDictionary and that
        // call lands on the CBUUID key of the service-data map (SIGABRT).
        let advertisement = NSMutableDictionary()
        advertisement.setObject(NSArray(object: serviceUUID), forKey: CBAdvertisementDataServiceUUIDsKey as NSString)
        if advertisedFallback < 1 {
            let name = truncateUTF8(identity.deviceName, maxBytes: 12) as NSString
            advertisement.setObject(name, forKey: CBAdvertisementDataLocalNameKey as NSString)
        }
        if advertisedFallback < 2 {
            // The XPC encoder in startAdvertising: only accepts NSString keys.
            // A CBUUID key raises -[CBUUID UTF8String] and aborts the process.
            let serviceData = NSDictionary(object: payload as NSData, forKey: serviceUUID.uuidString as NSString)
            advertisement.setObject(serviceData, forKey: CBAdvertisementDataServiceDataKey as NSString)
        }
        peripheralManager.perform(#selector(CBPeripheralManager.startAdvertising(_:)), with: advertisement)
    }

    private func presencePayload(in advertisementData: [String: Any]) -> Data? {
        guard let raw = advertisementData[CBAdvertisementDataServiceDataKey] else { return nil }
        let uuid = CBUUID(string: ProtocolConstants.bleServiceUUID)
        if let typed = raw as? [CBUUID: Data], let data = typed[uuid] {
            return data
        }
        guard let dictionary = raw as? NSDictionary else { return nil }
        if let data = dictionary[uuid] as? Data { return data }
        if let data = dictionary[uuid.uuidString] as? Data { return data }
        return dictionary[ProtocolConstants.bleServiceUUID] as? Data
    }

    private func store(_ peer: DiscoveredPeer) {
        lock.lock()
        var merged = peers[peer.deviceId] ?? peer
        merged.deviceName = peer.deviceName.isEmpty ? merged.deviceName : peer.deviceName
        merged.platform = peer.publicKeyX963.isEmpty ? merged.platform : peer.platform
        merged.protocolVersion = peer.protocolVersion
        if !peer.publicKeyX963.isEmpty {
            merged.publicKeyX963 = peer.publicKeyX963
        }
        merged.capabilities = peer.capabilities.isEmpty ? merged.capabilities : peer.capabilities
        merged.transports.formUnion(peer.transports)
        merged.rssi = peer.rssi ?? merged.rssi
        merged.lastSeen = Date()
        peers[merged.deviceId] = merged
        let snapshot = Array(peers.values)
        lock.unlock()
        onUpdate?(snapshot)
    }

    func snapshot() -> [DiscoveredPeer] {
        lock.lock()
        defer { lock.unlock() }
        return Array(peers.values)
    }
}

import CryptoKit
import Foundation
import Network

final class DeviceDiscoveryManager {
    var onDevices: (([NearbyDevice]) -> Void)?

    private let identity: DeviceIdentity
    private var ble: BLEDiscovery?
    private let lan: LANDiscovery
    private let pairing: PairingStore
    private let lock = NSLock()
    private var blePeers: [UUID: DiscoveredPeer] = [:]
    private var lanPeers: [UUID: DiscoveredPeer] = [:]
    private var announced: Set<UUID> = []

    init(identity: DeviceIdentity, pairing: PairingStore) {
        self.identity = identity
        self.pairing = pairing
        lan = LANDiscovery(identity: identity)
        lan.onUpdate = { [weak self] peers in
            self?.replaceLAN(peers)
        }
    }

    func start(listener: NWListener, bluetooth: Bool) {
        lan.start(listener: listener)
        guard bluetooth, ble == nil else { return }
        let discovery = BLEDiscovery(identity: identity)
        discovery.onUpdate = { [weak self] peers in
            self?.replaceBLE(peers)
        }
        ble = discovery
    }

    func stop() {
        ble?.stop()
        lan.stop()
    }

    func refreshAdvertisement() {
        lan.publish()
        ble?.refreshAdvertisement()
    }

    func republish() {
        publish()
    }

    private func replaceBLE(_ peers: [DiscoveredPeer]) {
        lock.lock()
        blePeers = Dictionary(uniqueKeysWithValues: peers.map { ($0.deviceId, $0) })
        lock.unlock()
        publish()
    }

    private func replaceLAN(_ peers: [DiscoveredPeer]) {
        lock.lock()
        lanPeers = Dictionary(uniqueKeysWithValues: peers.map { ($0.deviceId, $0) })
        lock.unlock()
        publish()
    }

    private func publish() {
        lock.lock()
        let bleSnapshot = blePeers
        let lanSnapshot = lanPeers
        lock.unlock()
        var ids = Set(bleSnapshot.keys)
        ids.formUnion(lanSnapshot.keys)
        let devices = ids.compactMap { id -> NearbyDevice? in
            merge(id: id, ble: bleSnapshot[id], lan: lanSnapshot[id])
        }.sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
        var fresh: [NearbyDevice] = []
        lock.lock()
        for device in devices where !announced.contains(device.deviceId) {
            announced.insert(device.deviceId)
            fresh.append(device)
        }
        announced = announced.intersection(ids)
        lock.unlock()
        for device in fresh {
            ndLog(.discovery, "Found device \(device.deviceName)")
            if device.transports.contains(.localNetwork) {
                ndLog(.discovery, "Transport candidate: LAN")
            } else if device.transports.contains(.bluetooth) {
                ndLog(.discovery, "Transport candidate: BLE")
            }
        }
        onDevices?(devices)
    }

    private func merge(id: UUID, ble: DiscoveredPeer?, lan: DiscoveredPeer?) -> NearbyDevice? {
        guard ble != nil || lan != nil else { return nil }
        let publicKey = lan?.publicKeyX963.isEmpty == false ? lan!.publicKeyX963 : (ble?.publicKeyX963 ?? Data())
        let fingerprint = publicKey.isEmpty ? Data() : Data(SHA256.hash(data: publicKey))
        let trust: TrustState = fingerprint.isEmpty ? .unknown : pairing.evaluate(deviceId: id, publicKeyFingerprint: fingerprint)
        var transports = Set<TransportKind>()
        if ble != nil { transports.insert(.bluetooth) }
        if lan != nil { transports.insert(.localNetwork) }
        let name = lan?.deviceName ?? ble?.deviceName ?? "Device"
        let platform = lan?.platform ?? ble?.platform ?? .windows
        let version = lan?.protocolVersion ?? ble?.protocolVersion ?? Int(ProtocolConstants.version)
        let capabilities = !(lan?.capabilities.isEmpty ?? true) ? lan!.capabilities : (ble?.capabilities ?? [])
        return NearbyDevice(
            deviceId: id,
            deviceName: name,
            platform: platform,
            protocolVersion: version,
            publicKeyX963: publicKey,
            capabilities: capabilities,
            transports: transports,
            lanService: lan?.lanService,
            rssi: ble?.rssi,
            trust: trust,
            lastSeen: max(lan?.lastSeen ?? .distantPast, ble?.lastSeen ?? .distantPast)
        )
    }
}

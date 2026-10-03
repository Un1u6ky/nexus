import CryptoKit
import Foundation
@testable import NearbyDropCore

struct PairingTests {
    func trustIsBoundToKeyNotName() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = PairingStore(fileURL: directory.appendingPathComponent("trust.json"))
        let fingerprint = Data(SHA256.hash(data: Data("key-a".utf8)))
        let other = Data(SHA256.hash(data: Data("key-b".utf8)))
        let id = UUID()
        store.trust(TrustedDeviceRecord(
            deviceId: id,
            deviceName: "Windows PC",
            platform: .windows,
            publicKeyFingerprint: fingerprint,
            certificateFingerprint: Data(repeating: 1, count: 32),
            state: .trusted
        ))
        try expectEqual(store.evaluate(deviceId: id, publicKeyFingerprint: fingerprint), .trusted)
        try expectEqual(store.evaluate(deviceId: id, publicKeyFingerprint: other), .unknown)
        store.trust(TrustedDeviceRecord(
            deviceId: id,
            deviceName: "Renamed PC",
            platform: .windows,
            publicKeyFingerprint: fingerprint,
            certificateFingerprint: Data(repeating: 1, count: 32),
            state: .trusted
        ))
        try expectEqual(store.evaluate(deviceId: id, publicKeyFingerprint: fingerprint), .trusted)
        try expectEqual(store.all().first?.deviceName, "Renamed PC")
        store.block(
            deviceId: id,
            deviceName: "Renamed PC",
            platform: .windows,
            publicKeyFingerprint: fingerprint,
            certificateFingerprint: Data(repeating: 1, count: 32)
        )
        try expectEqual(store.evaluate(deviceId: id, publicKeyFingerprint: fingerprint), .blocked)
        store.remove(deviceId: id)
        try expectEqual(store.evaluate(deviceId: id, publicKeyFingerprint: fingerprint), .unknown)
        try expect(store.all().isEmpty)
    }

    func transportSelectorPrefersLAN() throws {
        let id = UUID()
        let lan = NearbyDevice(
            deviceId: id,
            deviceName: "Windows PC",
            platform: .windows,
            protocolVersion: 1,
            publicKeyX963: Data(repeating: 4, count: 65),
            capabilities: [.fileTransfer],
            transports: [.localNetwork, .bluetooth],
            lanService: LANService(name: "pc", type: "_nearbydrop._tcp", domain: "local.")
        )
        try expectEqual(TransportSelector.select(lan), .localNetwork)
        var bleOnly = lan
        bleOnly.transports = [.bluetooth]
        bleOnly.lanService = nil
        try expect(TransportSelector.select(bleOnly) == nil)
    }
}

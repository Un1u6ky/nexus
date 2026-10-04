import Foundation

enum BLEAdvertisement {
    static func encodePresence(deviceId: UUID, capabilityBits: UInt16) -> Data {
        var data = Data()
        data.append(ProtocolConstants.version)
        data.appendUInt16(capabilityBits)
        data.append(deviceId.wireBytes)
        return data
    }

    static func decodePresence(_ data: Data) -> (version: UInt8, capabilityBits: UInt16, deviceId: UUID)? {
        guard data.count == 19 else { return nil }
        let version = data[data.startIndex]
        guard version == ProtocolConstants.version else { return nil }
        let bits = data.subdata(in: (data.startIndex + 1)..<(data.startIndex + 3)).withUnsafeBytes {
            UInt16(bigEndian: $0.load(as: UInt16.self))
        }
        let idBytes = data.subdata(in: (data.startIndex + 3)..<(data.startIndex + 19))
        guard let deviceId = UUID(wireBytes: idBytes) else { return nil }
        return (version, bits, deviceId)
    }

    static func encodeInfo(identity: DeviceIdentity) -> Data {
        let name = Data(truncateUTF8(identity.deviceName, maxBytes: ProtocolConstants.maxDeviceNameBytes).utf8)
        var data = Data()
        data.append(ProtocolConstants.version)
        data.append(identity.platform.code)
        data.appendUInt16(CapabilityBits.pack(identity.capabilities))
        data.append(identity.deviceId.wireBytes)
        data.append(UInt8(min(name.count, 255)))
        data.append(name.prefix(255))
        data.append(UInt8(identity.publicKeyX963.count))
        data.append(identity.publicKeyX963)
        return data
    }

    static func decodeInfo(_ data: Data) -> DiscoveredPeer? {
        guard data.count >= 22 else { return nil }
        var reader = BinaryReader(data: data)
        guard let version = try? reader.uint8(), version == ProtocolConstants.version else { return nil }
        guard let platformCode = try? reader.uint8(), let platform = DevicePlatform(code: platformCode) else { return nil }
        guard let bits = try? reader.uint16() else { return nil }
        guard let idBytes = try? reader.take(16), let deviceId = UUID(wireBytes: idBytes) else { return nil }
        guard let nameLength = try? reader.uint8(), let nameData = try? reader.take(Int(nameLength)) else { return nil }
        guard let keyLength = try? reader.uint8(), let key = try? reader.take(Int(keyLength)) else { return nil }
        guard key.count == 65, key.first == 0x04 else { return nil }
        let name = String(data: nameData, encoding: .utf8) ?? "Device"
        return DiscoveredPeer(
            deviceId: deviceId,
            deviceName: name,
            platform: platform,
            protocolVersion: Int(version),
            publicKeyX963: key,
            capabilities: CapabilityBits.unpack(bits),
            transports: [.bluetooth],
            lanService: nil,
            rssi: nil,
            lastSeen: Date()
        )
    }
}

import CryptoKit
import Foundation

enum Canonical {
    static func helloBytes(
        deviceId: UUID,
        deviceName: String,
        platform: DevicePlatform,
        protocolVersion: UInt8,
        capabilityBits: UInt16,
        publicKeyX963: Data,
        nonce: Data,
        certificateFingerprint: Data
    ) -> Data {
        var data = Data("NX-HELLO".utf8)
        data.append(deviceId.wireBytes)
        let name = Data(deviceName.utf8)
        data.appendUInt16(UInt16(name.count))
        data.append(name)
        data.append(platform.code)
        data.append(protocolVersion)
        data.appendUInt16(capabilityBits)
        data.append(publicKeyX963)
        data.append(nonce)
        data.append(certificateFingerprint)
        return data
    }

    static func pairRequestBytes(deviceId: UUID, nonce: Data) -> Data {
        var data = Data("NX-PAIR-REQ".utf8)
        data.append(deviceId.wireBytes)
        data.append(nonce)
        return data
    }

    static func pairResponseBytes(deviceId: UUID, accepted: Bool, nonce: Data) -> Data {
        var data = Data("NX-PAIR-RES".utf8)
        data.append(deviceId.wireBytes)
        data.append(accepted ? 1 : 0)
        data.append(nonce)
        return data
    }
}

enum SignatureCodec {
    static func sign(_ payload: Data, with key: P256.Signing.PrivateKey) throws -> Data {
        try key.signature(for: payload).rawRepresentation
    }

    static func verify(_ payload: Data, signature raw: Data, publicKeyX963: Data) throws -> Bool {
        let key = try P256.Signing.PublicKey(x963Representation: publicKeyX963)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: raw)
        return key.isValidSignature(signature, for: payload)
    }
}

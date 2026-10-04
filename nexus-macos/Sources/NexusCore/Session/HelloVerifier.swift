import CryptoKit
import Foundation

struct VerifiedPeer: Sendable {
    var deviceId: UUID
    var deviceName: String
    var platform: DevicePlatform
    var publicKeyX963: Data
    var publicKeyFingerprint: Data
    var certificateFingerprint: Data
    var capabilities: [Capability]
}

enum HelloVerifier {
    static func verify(_ hello: HelloMessage, tlsCertificateDER: Data) throws -> VerifiedPeer {
        guard hello.protocolVersion == Int(ProtocolConstants.version) else {
            throw NearbyError.protocolViolation("Unsupported protocol version")
        }
        guard hello.deviceName.utf8.count <= ProtocolConstants.maxDeviceNameBytes, !hello.deviceName.isEmpty else {
            throw NearbyError.protocolViolation("Device name is invalid")
        }
        guard let deviceId = UUID(uuidString: hello.deviceId),
              let platform = DevicePlatform(rawValue: hello.platform),
              let publicKey = Data(base64Encoded: hello.publicKey),
              publicKey.count == 65, publicKey.first == 0x04,
              let nonce = Data(base64Encoded: hello.nonce), nonce.count == 16,
              let signature = Data(base64Encoded: hello.signature), signature.count == 64,
              let claimedFingerprint = Hex.decode(hello.certificateFingerprint), claimedFingerprint.count == 32
        else {
            throw NearbyError.identityMismatch
        }
        let actualFingerprint = Data(SHA256.hash(data: tlsCertificateDER))
        guard constantTimeEqual(claimedFingerprint, actualFingerprint) else {
            throw NearbyError.identityMismatch
        }
        let capabilities = hello.capabilities.map { Capability(rawValue: $0) }
        let payload = Canonical.helloBytes(
            deviceId: deviceId,
            deviceName: hello.deviceName,
            platform: platform,
            protocolVersion: ProtocolConstants.version,
            capabilityBits: CapabilityBits.pack(capabilities),
            publicKeyX963: publicKey,
            nonce: nonce,
            certificateFingerprint: claimedFingerprint
        )
        guard try SignatureCodec.verify(payload, signature: signature, publicKeyX963: publicKey) else {
            throw NearbyError.identityMismatch
        }
        return VerifiedPeer(
            deviceId: deviceId,
            deviceName: hello.deviceName,
            platform: platform,
            publicKeyX963: publicKey,
            publicKeyFingerprint: Data(SHA256.hash(data: publicKey)),
            certificateFingerprint: actualFingerprint,
            capabilities: capabilities
        )
    }

    static func verifyPairRequest(_ request: PairRequestMessage, peer: VerifiedPeer) throws -> Data {
        guard UUID(uuidString: request.deviceId) == peer.deviceId,
              let nonce = Data(base64Encoded: request.nonce), nonce.count == 16,
              let signature = Data(base64Encoded: request.signature), signature.count == 64
        else {
            throw NearbyError.identityMismatch
        }
        let payload = Canonical.pairRequestBytes(deviceId: peer.deviceId, nonce: nonce)
        guard try SignatureCodec.verify(payload, signature: signature, publicKeyX963: peer.publicKeyX963) else {
            throw NearbyError.identityMismatch
        }
        return nonce
    }

    static func verifyPairResponse(_ response: PairResponseMessage, peer: VerifiedPeer, nonce: Data) throws {
        guard UUID(uuidString: response.deviceId) == peer.deviceId,
              let echoed = Data(base64Encoded: response.nonce),
              constantTimeEqual(echoed, nonce),
              let signature = Data(base64Encoded: response.signature), signature.count == 64
        else {
            throw NearbyError.identityMismatch
        }
        let payload = Canonical.pairResponseBytes(deviceId: peer.deviceId, accepted: response.accepted, nonce: nonce)
        guard try SignatureCodec.verify(payload, signature: signature, publicKeyX963: peer.publicKeyX963) else {
            throw NearbyError.identityMismatch
        }
    }
}

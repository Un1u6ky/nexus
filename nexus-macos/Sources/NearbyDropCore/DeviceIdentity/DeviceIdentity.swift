import CryptoKit
import Foundation
import Security

public final class DeviceIdentity: @unchecked Sendable {
    public let deviceId: UUID
    public let platform: DevicePlatform
    public let protocolVersion: Int
    public let publicKeyX963: Data
    public let certificateDER: Data
    public let capabilities: [Capability]
    let privateKey: P256.Signing.PrivateKey

    private let lock = NSLock()
    private var nameStorage: String

    public var deviceName: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return nameStorage
        }
        set {
            lock.lock()
            nameStorage = truncateUTF8(newValue, maxBytes: ProtocolConstants.maxDeviceNameBytes)
            lock.unlock()
        }
    }

    public var publicKeyFingerprint: Data {
        Data(SHA256.hash(data: publicKeyX963))
    }

    public var certificateFingerprint: Data {
        Data(SHA256.hash(data: certificateDER))
    }

    init(
        deviceId: UUID,
        deviceName: String,
        privateKey: P256.Signing.PrivateKey,
        certificateDER: Data,
        capabilities: [Capability] = [.fileTransfer]
    ) {
        self.deviceId = deviceId
        self.platform = .macos
        self.protocolVersion = Int(ProtocolConstants.version)
        self.privateKey = privateKey
        self.publicKeyX963 = privateKey.publicKey.x963Representation
        self.certificateDER = certificateDER
        self.capabilities = capabilities
        self.nameStorage = truncateUTF8(deviceName, maxBytes: ProtocolConstants.maxDeviceNameBytes)
    }

    public static func generateEphemeral(name: String, deviceId: UUID = UUID()) throws -> DeviceIdentity {
        let key = P256.Signing.PrivateKey()
        let certificate = try SelfSignedCertificate.make(privateKey: key, commonName: commonName(for: deviceId))
        return DeviceIdentity(deviceId: deviceId, deviceName: name, privateKey: key, certificateDER: certificate)
    }

    public func sign(_ data: Data) throws -> Data {
        try SignatureCodec.sign(data, with: privateKey)
    }

    public func makeHello() throws -> HelloMessage {
        let nonce = RandomBytes.generate(count: 16)
        let bits = CapabilityBits.pack(capabilities)
        let payload = Canonical.helloBytes(
            deviceId: deviceId,
            deviceName: deviceName,
            platform: platform,
            protocolVersion: ProtocolConstants.version,
            capabilityBits: bits,
            publicKeyX963: publicKeyX963,
            nonce: nonce,
            certificateFingerprint: certificateFingerprint
        )
        let signature = try sign(payload)
        return HelloMessage(
            deviceId: deviceId.uuidString.lowercased(),
            deviceName: deviceName,
            platform: platform.rawValue,
            protocolVersion: protocolVersion,
            publicKey: publicKeyX963.base64EncodedString(),
            capabilities: capabilities.map(\.rawValue),
            nonce: nonce.base64EncodedString(),
            certificateFingerprint: Hex.encode(certificateFingerprint),
            signature: signature.base64EncodedString()
        )
    }

    public func makePairRequest(nonce: Data) throws -> PairRequestMessage {
        let payload = Canonical.pairRequestBytes(deviceId: deviceId, nonce: nonce)
        let signature = try sign(payload)
        return PairRequestMessage(
            deviceId: deviceId.uuidString.lowercased(),
            nonce: nonce.base64EncodedString(),
            signature: signature.base64EncodedString()
        )
    }

    public func makePairResponse(accepted: Bool, nonce: Data) throws -> PairResponseMessage {
        let payload = Canonical.pairResponseBytes(deviceId: deviceId, accepted: accepted, nonce: nonce)
        let signature = try sign(payload)
        return PairResponseMessage(
            deviceId: deviceId.uuidString.lowercased(),
            accepted: accepted,
            nonce: nonce.base64EncodedString(),
            signature: signature.base64EncodedString()
        )
    }

    public func containsPrivateKeyMaterial(_ data: Data) -> Bool {
        let raw = privateKey.rawRepresentation
        return data.range(of: raw) != nil
    }

    static func commonName(for deviceId: UUID) -> String {
        "nd-" + deviceId.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

struct IdentityMetadata: Codable {
    var deviceId: String
    var deviceName: String
    var certificateDER: String
}

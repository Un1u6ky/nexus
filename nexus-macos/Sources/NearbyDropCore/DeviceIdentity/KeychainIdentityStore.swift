import CryptoKit
import Foundation
import Security

public final class KeychainIdentityStore: @unchecked Sendable {
    public let keyTag: String
    public let paths: AppPaths
    public let secIdentity: SecIdentity
    public let identity: DeviceIdentity

    public init(paths: AppPaths = .production(), keyTag: String = KeyTag.current()) throws {
        self.paths = paths
        self.keyTag = keyTag
        try paths.ensure()
        let loaded = try Self.loadOrCreate(paths: paths, keyTag: keyTag)
        self.identity = loaded.identity
        self.secIdentity = loaded.secIdentity
    }

    public func rename(_ name: String) throws {
        identity.deviceName = name
        try Self.writeMetadata(paths: paths, identity: identity)
        ndLog(.discovery, "Device name updated")
    }

    public static func delete(tag: String) {
        let tagData = Data(tag.utf8)
        let keyQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tagData,
        ]
        SecItemDelete(keyQuery as CFDictionary)
        let certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: certificateLabel(tag),
        ]
        SecItemDelete(certQuery as CFDictionary)
    }

    private static func loadOrCreate(paths: AppPaths, keyTag: String) throws -> (identity: DeviceIdentity, secIdentity: SecIdentity) {
        let metadata = try readMetadata(paths: paths)
        if let metadata, let existingKey = try copyKey(tag: keyTag), let certificate = Data(base64Encoded: metadata.certificateDER), let deviceId = UUID(uuidString: metadata.deviceId) {
            let privateKey = try P256.Signing.PrivateKey(x963Representation: existingKey)
            let identity = DeviceIdentity(
                deviceId: deviceId,
                deviceName: metadata.deviceName,
                privateKey: privateKey,
                certificateDER: certificate
            )
            let secIdentity = try importIdentity(certificateDER: certificate, tag: keyTag)
            return (identity, secIdentity)
        }

        delete(tag: keyTag)
        let privateKey = try createPrivateKey(tag: keyTag)
        let deviceId = UUID()
        let certificate = try SelfSignedCertificate.make(
            privateKey: privateKey,
            commonName: DeviceIdentity.commonName(for: deviceId)
        )
        let identity = DeviceIdentity(
            deviceId: deviceId,
            deviceName: Host.current().localizedName ?? "Mac",
            privateKey: privateKey,
            certificateDER: certificate
        )
        try writeMetadata(paths: paths, identity: identity)
        let secIdentity = try importIdentity(certificateDER: certificate, tag: keyTag)
        ndLog(.pairing, "Created device identity")
        return (identity, secIdentity)
    }

    private static func readMetadata(paths: AppPaths) throws -> IdentityMetadata? {
        guard FileManager.default.fileExists(atPath: paths.identityFile.path) else { return nil }
        let data = try Data(contentsOf: paths.identityFile)
        return try JSONDecoder().decode(IdentityMetadata.self, from: data)
    }

    private static func writeMetadata(paths: AppPaths, identity: DeviceIdentity) throws {
        let metadata = IdentityMetadata(
            deviceId: identity.deviceId.uuidString.lowercased(),
            deviceName: identity.deviceName,
            certificateDER: identity.certificateDER.base64EncodedString()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(metadata)
        try data.write(to: paths.identityFile, options: [.atomic])
    }

    private static func createPrivateKey(tag: String) throws -> P256.Signing.PrivateKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Data(tag.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecAttrLabel as String: "Nearby Drop Identity",
            ] as [String: Any],
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let message = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw NearbyError.keychain("Unable to create identity key (\(message))")
        }
        guard let data = SecKeyCopyExternalRepresentation(secKey, &error) as Data? else {
            throw NearbyError.keychain("Unable to export identity key")
        }
        return try P256.Signing.PrivateKey(x963Representation: data)
    }

    private static func copyKey(tag: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(tag.utf8),
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let key = item else {
            throw NearbyError.keychain("Unable to read identity key (\(status))")
        }
        let secKey = key as! SecKey
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(secKey, &error) as Data? else {
            throw NearbyError.keychain("Unable to export identity key")
        }
        return data
    }

    private static func importIdentity(certificateDER: Data, tag: String) throws -> SecIdentity {
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw NearbyError.tls("Certificate was rejected")
        }
        let label = certificateLabel(tag)
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label,
        ]
        SecItemDelete(deleteQuery as CFDictionary)
        let add: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: label,
        ]
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
            throw NearbyError.keychain("Unable to store certificate (\(addStatus))")
        }
        return try findIdentity(matching: certificateDER)
    }

    private static func findIdentity(matching certificateDER: Data) throws -> SecIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let identities = item as? [SecIdentity] else {
            throw NearbyError.keychain("TLS identity is not available (\(status))")
        }
        for identity in identities {
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
                continue
            }
            let der = SecCertificateCopyData(certificate) as Data
            if der == certificateDER {
                return identity
            }
        }
        throw NearbyError.keychain("TLS identity did not match the device certificate")
    }

    private static func certificateLabel(_ tag: String) -> String {
        "NearbyDrop \(tag)"
    }
}

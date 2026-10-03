import CryptoKit
import Foundation
import Security
@testable import NearbyDropCore

struct IdentityTests {
    func signVerifyAndPublicExportOmitsPrivateKey() throws {
        let identity = try DeviceIdentity.generateEphemeral(name: "Test Mac")
        let hello = try identity.makeHello()
        let exported = try JSONEncoder().encode(hello)
        try expect(!identity.containsPrivateKeyMaterial(exported))
        try expect(!identity.publicKeyX963.contains(identity.privateKey.rawRepresentation))
        try expectEqual(identity.publicKeyX963.count, 65)
        let peer = try HelloVerifier.verify(hello, tlsCertificateDER: identity.certificateDER)
        try expectEqual(peer.deviceId, identity.deviceId)
        try expectEqual(peer.deviceName, "Test Mac")
    }

    func tamperedNameFailsVerification() throws {
        let identity = try DeviceIdentity.generateEphemeral(name: "Test Mac")
        var hello = try identity.makeHello()
        hello.deviceName = "Other"
        try expectThrows {
            try HelloVerifier.verify(hello, tlsCertificateDER: identity.certificateDER)
        }
    }

    func certificateParsesAndMatchesKey() throws {
        let identity = try DeviceIdentity.generateEphemeral(name: "Cert")
        guard let certificate = SecCertificateCreateWithData(nil, identity.certificateDER as CFData) else {
            throw TestFailure(description: "Security rejected the certificate")
        }
        guard let key = SecCertificateCopyKey(certificate),
              let external = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw TestFailure(description: "Certificate had no public key")
        }
        try expectEqual(external, identity.publicKeyX963)
        var trust: SecTrust?
        SecTrustCreateWithCertificates(certificate, nil, &trust)
        guard let trust else {
            throw TestFailure(description: "Trust object missing")
        }
        SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
        var error: CFError?
        try expect(SecTrustEvaluateWithError(trust, &error), "certificate signature was not accepted")
    }

    func pairingSignatures() throws {
        let identity = try DeviceIdentity.generateEphemeral(name: "Pair")
        let hello = try identity.makeHello()
        let peer = try HelloVerifier.verify(hello, tlsCertificateDER: identity.certificateDER)
        let nonce = Data(repeating: 3, count: 16)
        let request = try identity.makePairRequest(nonce: nonce)
        let parsed = try HelloVerifier.verifyPairRequest(request, peer: peer)
        try expectEqual(parsed, nonce)
        let response = try identity.makePairResponse(accepted: true, nonce: nonce)
        try HelloVerifier.verifyPairResponse(response, peer: peer, nonce: nonce)
    }
}

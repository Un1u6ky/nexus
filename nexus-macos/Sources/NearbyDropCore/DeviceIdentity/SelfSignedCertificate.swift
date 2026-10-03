import CryptoKit
import Foundation
import Security

enum SelfSignedCertificate {
    private static let ecPublicKey: [UInt64] = [1, 2, 840, 10045, 2, 1]
    private static let prime256v1: [UInt64] = [1, 2, 840, 10045, 3, 1, 7]
    private static let ecdsaWithSHA256: [UInt64] = [1, 2, 840, 10045, 4, 3, 2]

    static func make(privateKey: P256.Signing.PrivateKey, commonName: String, notBefore: Date = Date().addingTimeInterval(-86_400), notAfter: Date = Date().addingTimeInterval(10 * 365 * 86_400)) throws -> Data {
        let publicPoint = privateKey.publicKey.x963Representation
        guard publicPoint.count == 65, publicPoint.first == 0x04 else {
            throw NearbyError.tls("Unexpected P-256 public key")
        }
        let algorithm = ASN1.sequence(ASN1.oid(ecdsaWithSHA256))
        let spki = ASN1.sequence(
            ASN1.sequence(ASN1.oid(ecPublicKey), ASN1.oid(prime256v1)),
            ASN1.bitString(publicPoint)
        )
        let name = ASN1.commonName(commonName)
        var serial = RandomBytes.generate(count: 8)
        serial[0] &= 0x7F
        if serial.allSatisfy({ $0 == 0 }) {
            serial[serial.count - 1] = 1
        }
        let tbs = ASN1.sequence(
            ASN1.integer(serial),
            algorithm,
            name,
            ASN1.sequence(ASN1.utcTime(notBefore), ASN1.utcTime(notAfter)),
            name,
            spki
        )
        let signature = try privateKey.signature(for: tbs).derRepresentation
        return ASN1.sequence(tbs, algorithm, ASN1.bitString(signature))
    }
}

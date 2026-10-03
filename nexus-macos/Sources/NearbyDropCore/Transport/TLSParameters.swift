import Foundation
import Network
import Security

final class PeerCertBox: @unchecked Sendable {
    private let lock = NSLock()
    private var der: Data?

    func set(_ data: Data?) {
        lock.lock()
        der = data
        lock.unlock()
    }

    func get() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return der
    }

    func waitForCertificate() async -> Data? {
        if let existing = get() { return existing }
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(20))
            if let existing = get() { return existing }
        }
        return get()
    }
}

enum TLSParameters {
    static func make(identity: SecIdentity, peerCert: PeerCertBox, loopbackOnly: Bool) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        guard let localIdentity = sec_identity_create(identity) else {
            throw NearbyError.tls("Could not use the local certificate")
        }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, localIdentity)
        sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
        let verifyQueue = DispatchQueue(label: "nearbydrop.tls.verify")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            ndLog(.transport, "TLS verify invoked", verbose: true)
            guard let der = copyPeerCertificate(trust) else {
                ndLog(.error, "TLS verify could not read the peer certificate")
                complete(false)
                return
            }
            peerCert.set(der)
            ndLog(.transport, "TLS peer certificate captured", verbose: true)
            complete(true)
        }, verifyQueue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.connectionTimeout = 10
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = !loopbackOnly
        if loopbackOnly {
            parameters.requiredInterfaceType = .loopback
        }
        return parameters
    }

    private static func copyPeerCertificate(_ trust: sec_trust_t) -> Data? {
        let trustRef = sec_trust_copy_ref(trust).takeRetainedValue()
        guard let certificates = SecTrustCopyCertificateChain(trustRef) as? [SecCertificate],
              let certificate = certificates.first else {
            return nil
        }
        return SecCertificateCopyData(certificate) as Data
    }
}

import Foundation

enum Handshake {
    static func initiate(
        channel: TransferLink,
        identity: DeviceIdentity,
        pairing: PairingStore,
        tlsCertificateDER: Data,
        expectedPublicKey: Data?
    ) async throws -> VerifiedPeer {
        let peer = try await exchangeHello(channel: channel, identity: identity, tlsCertificateDER: tlsCertificateDER)
        if let expectedPublicKey, expectedPublicKey != peer.publicKeyX963 {
            throw NearbyError.identityMismatch
        }
        if pairing.evaluate(deviceId: peer.deviceId, publicKeyFingerprint: peer.publicKeyFingerprint) == .blocked {
            throw NearbyError.blocked
        }
        let nonce = RandomBytes.generate(count: 16)
        let request = try identity.makePairRequest(nonce: nonce)
        try await channel.send(.pairRequest(request))
        let incoming = try await channel.receive(timeout: Timeouts.pairing)
        guard case .pairResponse(let response) = incoming else {
            throw NearbyError.protocolViolation("Expected PAIR_RESPONSE")
        }
        try HelloVerifier.verifyPairResponse(response, peer: peer, nonce: nonce)
        guard response.accepted else {
            ndLog(.pairing, "Pairing rejected")
            throw NearbyError.rejected
        }
        if pairing.evaluate(deviceId: peer.deviceId, publicKeyFingerprint: peer.publicKeyFingerprint) == .unknown {
            pairing.trust(record(for: peer))
        } else {
            ndLog(.pairing, "Device trusted")
        }
        return peer
    }

    static func respond(
        channel: TransferLink,
        identity: DeviceIdentity,
        pairing: PairingStore,
        tlsCertificateDER: Data,
        prompt: (PairingPrompt) async -> Bool
    ) async throws -> VerifiedPeer {
        let peer = try await exchangeHello(channel: channel, identity: identity, tlsCertificateDER: tlsCertificateDER)
        let incoming = try await channel.receive(timeout: Timeouts.pairing)
        guard case .pairRequest(let request) = incoming else {
            throw NearbyError.protocolViolation("Expected PAIR_REQUEST")
        }
        let nonce = try HelloVerifier.verifyPairRequest(request, peer: peer)
        ndLog(.pairing, "Pair request received")
        let accepted: Bool
        switch pairing.evaluate(deviceId: peer.deviceId, publicKeyFingerprint: peer.publicKeyFingerprint) {
        case .trusted:
            accepted = true
            ndLog(.pairing, "Device trusted")
        case .blocked:
            accepted = false
            ndLog(.pairing, "Device blocked")
        case .unknown:
            let allow = await prompt(PairingPrompt(
                deviceId: peer.deviceId,
                deviceName: peer.deviceName,
                platform: peer.platform.rawValue,
                fingerprintHex: Hex.encode(peer.publicKeyFingerprint)
            ))
            if allow {
                pairing.trust(record(for: peer))
                accepted = true
            } else {
                pairing.block(
                    deviceId: peer.deviceId,
                    deviceName: peer.deviceName,
                    platform: peer.platform,
                    publicKeyFingerprint: peer.publicKeyFingerprint,
                    certificateFingerprint: peer.certificateFingerprint
                )
                accepted = false
            }
        }
        let response = try identity.makePairResponse(accepted: accepted, nonce: nonce)
        try await channel.send(.pairResponse(response))
        if !accepted {
            throw NearbyError.rejected
        }
        return peer
    }

    private static func exchangeHello(
        channel: TransferLink,
        identity: DeviceIdentity,
        tlsCertificateDER: Data
    ) async throws -> VerifiedPeer {
        let hello = try identity.makeHello()
        try await channel.send(.hello(hello))
        let incoming = try await channel.receive(timeout: Timeouts.handshake)
        guard case .hello(let message) = incoming else {
            throw NearbyError.protocolViolation("Expected HELLO")
        }
        let peer = try HelloVerifier.verify(message, tlsCertificateDER: tlsCertificateDER)
        guard peer.deviceId != identity.deviceId else {
            throw NearbyError.identityMismatch
        }
        ndLog(.transport, "Hello from \(peer.deviceName)")
        return peer
    }

    private static func record(for peer: VerifiedPeer) -> TrustedDeviceRecord {
        TrustedDeviceRecord(
            deviceId: peer.deviceId,
            deviceName: peer.deviceName,
            platform: peer.platform,
            publicKeyFingerprint: peer.publicKeyFingerprint,
            certificateFingerprint: peer.certificateFingerprint,
            state: .trusted
        )
    }
}

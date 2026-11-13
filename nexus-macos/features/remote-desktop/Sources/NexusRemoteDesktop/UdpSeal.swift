import CryptoKit
import Foundation

enum UdpSeal {
    static func seal(key: Data, extra: Data, plain: Data) -> Data? {
        guard let nonce = try? AES.GCM.Nonce(),
              let sealed = try? AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce, authenticating: extra) else {
            return nil
        }
        var output = Data()
        nonce.withUnsafeBytes { output.append(contentsOf: $0) }
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    static func open(key: Data, extra: Data, sealed: Data) -> Data? {
        guard key.count == 32, sealed.count >= 28 else { return nil }
        let nonceBytes = sealed.prefix(12)
        let cipher = sealed.dropFirst(12).dropLast(16)
        let tag = sealed.suffix(16)
        guard let nonce = try? AES.GCM.Nonce(data: nonceBytes),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: extra) else {
            return nil
        }
        return plain
    }
}

enum DesktopGuard {
    static func protect(_ packet: DesktopPacket, key: Data?) -> DesktopPacket {
        guard let key, key.count == 32, !clear(packet.kind), let sealed = UdpSeal.seal(key: key, extra: header(packet), plain: packet.payload) else {
            return packet
        }
        return copy(packet, sealed)
    }

    static func reveal(_ packet: DesktopPacket, key: Data?) -> DesktopPacket? {
        if clear(packet.kind) { return packet }
        guard let key, key.count == 32, let plain = UdpSeal.open(key: key, extra: header(packet), sealed: packet.payload) else {
            return nil
        }
        return copy(packet, plain)
    }

    private static func clear(_ kind: DesktopPacketKind) -> Bool {
        kind == .hello || kind == .accept || kind == .reject || kind == .probe || kind == .present
    }

    private static func header(_ packet: DesktopPacket) -> Data {
        var bytes = [UInt8](repeating: 0, count: DesktopPacket.headerSize)
        var copy = packet
        copy.writeHeader(into: &bytes)
        return Data(bytes)
    }

    private static func copy(_ packet: DesktopPacket, _ payload: Data) -> DesktopPacket {
        DesktopPacket(
            kind: packet.kind,
            flags: packet.flags,
            session: packet.session,
            frameID: packet.frameID,
            fragmentIndex: packet.fragmentIndex,
            fragmentCount: packet.fragmentCount,
            timestamp: packet.timestamp,
            width: packet.width,
            height: packet.height,
            payload: payload
        )
    }
}

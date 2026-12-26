import CryptoKit
import Foundation

/// Reconnect hints only. The handshake still checks the current trust key.
enum BlePeerCache {
    static func retained(_ saved: [UUID: UUID], trusted: Set<UUID>) -> [UUID: UUID] {
        saved.filter { trusted.contains($0.value) }
    }

    static func remember(_ peripheral: UUID, for peer: UUID, in saved: [UUID: UUID]) -> [UUID: UUID] {
        var updated = saved.filter { $0.value != peer }
        updated[peripheral] = peer
        return updated
    }
}

enum NotificationBleWire {
    static func proof(_ secret: Data, role: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(role.utf8), using: SymmetricKey(data: secret)).prefix(16))
    }

    static func open(_ packet: Data, key: Data) -> (sequence: UInt64, json: String)? {
        guard packet.count >= 36, key.count == 32,
              let box = try? AES.GCM.SealedBox(combined: packet),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)), plain.count >= 8,
              let json = String(data: plain.dropFirst(8), encoding: .utf8) else { return nil }
        let sequence = plain.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return (sequence, json)
    }
}

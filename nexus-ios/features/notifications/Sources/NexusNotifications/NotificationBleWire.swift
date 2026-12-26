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
    // Three 17-byte writes also fit the default ATT MTU and older GATT servers.
    static func quietWrites(on: Bool, since: UInt64, sequence: UInt64, key: Data) -> [Data] {
        guard key.count == 32, sequence > 0, since <= Int64.max else { return [] }
        var body = withUnsafeBytes(of: sequence.bigEndian) { Data($0) }
        withUnsafeBytes(of: since.bigEndian) { body.append(contentsOf: $0) }
        body.append(contentsOf: [0, 0, 0, on ? 1 : 0])
        guard let packet = try? AES.GCM.seal(body, using: SymmetricKey(data: key),
                                             authenticating: Data("NEXUS-IOS-QUIET-1".utf8)).combined else { return [] }
        return (0..<3).map { part in
            Data([UInt8(8 + part)]) + packet.dropFirst(part * 16).prefix(16)
        }
    }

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

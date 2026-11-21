import CryptoKit
import Foundation
import Security

/// Version 2 of the pointer channel. The announcement `NXSK` carries a rotating id and the nonce of this run; a
/// computer seals what it sends to a peer with the key for that peer's nonce, so nothing recorded opens after the
/// peer restarts. Inside each sealed packet a counter that only grows stops a packet from being played twice.
enum PointerSeal {
    static let mark = Data("NXSE".utf8)
    static let version: UInt8 = 2
    static let nonceSize = 16
    static let announcementSize = 25 + nonceSize
    /// The counter and the 40-byte pointer packet.
    static let plainSize = 8 + PointerPacket.size

    static func announce(id: UUID, width: Int, height: Int, nonce: Data) -> Data {
        var bytes = Data(count: announcementSize)
        bytes.replaceSubrange(0..<4, with: Data("NXSK".utf8))
        bytes[4] = version
        bytes[5] = UInt8((width >> 8) & 0xFF)
        bytes[6] = UInt8(width & 0xFF)
        bytes[7] = UInt8((height >> 8) & 0xFF)
        bytes[8] = UInt8(height & 0xFF)
        let raw = withUnsafeBytes(of: id.uuid) { Data($0) }
        bytes.replaceSubrange(9..<25, with: raw)
        bytes.replaceSubrange(25..<announcementSize, with: nonce.prefix(nonceSize))
        return bytes
    }

    static func readAnnouncement(_ data: Data) -> (id: UUID, width: Int, height: Int, nonce: Data)? {
        let data = Data(data)
        guard data.count == announcementSize, data.prefix(4) == Data("NXSK".utf8), data[4] == version else { return nil }
        let width = (Int(data[5]) << 8) | Int(data[6])
        let height = (Int(data[7]) << 8) | Int(data[8])
        let raw = data.subdata(in: 9..<25)
        let uuid = raw.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        return (UUID(uuid: uuid), width, height, data.subdata(in: 25..<announcementSize))
    }

    /// The core's key context for packets sent to the computer whose announcement carried `nonce`.
    static func context(_ nonce: Data) -> Data {
        mark + nonce
    }

    static func nonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: nonceSize)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    static func seal(key: Data, counter: UInt64, packet: Data) -> Data? {
        guard key.count == 32, packet.count == PointerPacket.size, let nonce = try? AES.GCM.Nonce() else { return nil }
        var plain = Data(count: 8)
        for index in 0..<8 {
            plain[index] = UInt8((counter >> (56 - 8 * UInt64(index))) & 0xFF)
        }
        plain.append(packet)
        guard let sealed = try? AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce, authenticating: mark) else { return nil }
        var output = mark
        nonce.withUnsafeBytes { output.append(contentsOf: $0) }
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    static func open(key: Data, data: Data) -> (counter: UInt64, packet: Data)? {
        let data = Data(data)
        guard key.count == 32, data.count == 4 + 12 + plainSize + 16, data.prefix(4) == mark else { return nil }
        let nonceBytes = data.subdata(in: 4..<16)
        let cipher = data.subdata(in: 16..<(data.count - 16))
        let tag = data.suffix(16)
        guard let nonce = try? AES.GCM.Nonce(data: nonceBytes),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: mark),
              plain.count == plainSize else {
            return nil
        }
        let bytes = [UInt8](plain)
        var counter: UInt64 = 0
        for index in 0..<8 {
            counter = (counter << 8) | UInt64(bytes[index])
        }
        return (counter, Data(bytes[8...]))
    }
}

/// The sender's counter: microseconds since 1970, and always more than the last one. It keeps growing across a
/// restart of the sender, so the receiver can keep one number per device for as long as it runs.
public struct PointerCounter {
    private var last: UInt64 = 0

    public init() {}

    public mutating func next(now: Date = Date()) -> UInt64 {
        let micros = UInt64(max(0, now.timeIntervalSince1970 * 1_000_000))
        last = max(micros, last &+ 1)
        return last
    }
}

/// The receiver's side: the highest counter taken from each device. A packet that is not newer is dropped.
public struct PointerReplay {
    private var last: [UUID: UInt64] = [:]

    public init() {}

    public mutating func fresh(_ id: UUID, _ counter: UInt64) -> Bool {
        if let seen = last[id], counter <= seen { return false }
        last[id] = counter
        return true
    }
}

public extension PointerPacket {
    static func seal(_ packet: PointerPacket, key: Data, counter: UInt64) -> Data? {
        PointerSeal.seal(key: key, counter: counter, packet: packet.encode())
    }

    /// Opens with the key of the device the packet names, and takes it only when its counter is new.
    static func openMatching(_ data: Data, keys: [UUID: Data], replay: inout PointerReplay) -> PointerPacket? {
        for (id, key) in keys {
            guard let opened = PointerSeal.open(key: key, data: data),
                  let packet = decode(opened.packet),
                  packet.id == id else {
                continue
            }
            return replay.fresh(id, opened.counter) ? packet : nil
        }
        return nil
    }
}

/// Pointer announcements as the tests see them.
public enum PointerAnnouncement {
    public static func make(id: UUID, width: Int, height: Int, nonce: Data) -> Data {
        PointerSeal.announce(id: id, width: width, height: height, nonce: nonce)
    }

    public static func read(_ data: Data) -> (id: UUID, width: Int, height: Int, nonce: Data)? {
        PointerSeal.readAnnouncement(data)
    }
}

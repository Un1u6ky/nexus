import CryptoKit
import Foundation

enum PointerSeal {
    static let mark = Data("NXSE".utf8)

    static func announce(id: UUID, width: Int, height: Int, publicKey: Data) -> Data {
        var bytes = Data(count: 90)
        bytes[0] = UInt8(ascii: "N")
        bytes[1] = UInt8(ascii: "X")
        bytes[2] = UInt8(ascii: "S")
        bytes[3] = UInt8(ascii: "K")
        bytes[4] = 1
        bytes[5] = UInt8((width >> 8) & 0xFF)
        bytes[6] = UInt8(width & 0xFF)
        bytes[7] = UInt8((height >> 8) & 0xFF)
        bytes[8] = UInt8(height & 0xFF)
        let raw = withUnsafeBytes(of: id.uuid) { Data($0) }
        bytes.replaceSubrange(9..<25, with: raw)
        bytes.replaceSubrange(25..<90, with: publicKey.prefix(65))
        return bytes
    }

    static func readAnnouncement(_ data: Data) -> (id: UUID, width: Int, height: Int, publicKey: Data)? {
        guard data.count >= 90, data.prefix(4) == Data("NXSK".utf8), data[4] == 1 else { return nil }
        let width = (Int(data[5]) << 8) | Int(data[6])
        let height = (Int(data[7]) << 8) | Int(data[8])
        let raw = data.subdata(in: 9..<25)
        let uuid = raw.withUnsafeBytes { $0.load(as: uuid_t.self) }
        return (UUID(uuid: uuid), width, height, data.subdata(in: 25..<90))
    }

    static func seal(key: Data, packet: Data) -> Data? {
        guard let nonce = try? AES.GCM.Nonce(),
              let sealed = try? AES.GCM.seal(packet, using: SymmetricKey(data: key), nonce: nonce, authenticating: mark) else {
            return nil
        }
        var output = mark
        nonce.withUnsafeBytes { output.append(contentsOf: $0) }
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    static func open(key: Data, data: Data) -> Data? {
        guard data.count >= 32, data.prefix(4) == mark else { return nil }
        let nonceBytes = data.subdata(in: 4..<16)
        let cipher = data.dropFirst(16).dropLast(16)
        let tag = data.suffix(16)
        guard let nonce = try? AES.GCM.Nonce(data: nonceBytes),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: mark) else {
            return nil
        }
        return plain
    }
}

public extension PointerPacket {
    static func seal(_ packet: PointerPacket, key: Data) -> Data? {
        PointerSeal.seal(key: key, packet: packet.encode())
    }

    static func openMatching(_ data: Data, keys: [UUID: Data]) -> PointerPacket? {
        for (id, key) in keys {
            guard let plain = PointerSeal.open(key: key, data: data),
                  let packet = decode(plain),
                  packet.id == id else {
                continue
            }
            return packet
        }
        return nil
    }
}

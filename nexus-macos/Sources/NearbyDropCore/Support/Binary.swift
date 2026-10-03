import Foundation
import Security

extension Data {
    mutating func appendUInt8(_ value: UInt8) {
        append(value)
    }

    mutating func appendUInt16(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendUInt32(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendUInt64(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}

struct BinaryReader {
    let data: Data
    var offset: Int = 0

    var remaining: Int { data.count - offset }

    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, remaining >= count else {
            throw ProtocolError.malformed("truncated payload")
        }
        let slice = data.subdata(in: offset..<(offset + count))
        offset += count
        return slice
    }

    mutating func uint8() throws -> UInt8 {
        let bytes = try take(1)
        return bytes[bytes.startIndex]
    }

    mutating func uint16() throws -> UInt16 {
        let bytes = try take(2)
        return bytes.withUnsafeBytes { UInt16(bigEndian: $0.load(as: UInt16.self)) }
    }

    mutating func uint32() throws -> UInt32 {
        let bytes = try take(4)
        return bytes.withUnsafeBytes { UInt32(bigEndian: $0.load(as: UInt32.self)) }
    }

    mutating func uint64() throws -> UInt64 {
        let bytes = try take(8)
        return bytes.withUnsafeBytes { UInt64(bigEndian: $0.load(as: UInt64.self)) }
    }
}

extension UUID {
    var wireBytes: Data {
        withUnsafeBytes(of: uuid) { Data($0) }
    }

    init?(wireBytes: Data) {
        guard wireBytes.count == MemoryLayout<uuid_t>.size else { return nil }
        let tuple: uuid_t = wireBytes.withUnsafeBytes { raw in
            raw.load(as: uuid_t.self)
        }
        self.init(uuid: tuple)
    }
}

enum RandomBytes {
    static func generate(count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        if status != errSecSuccess {
            for index in 0..<count {
                data[index] = UInt8.random(in: 0...255)
            }
        }
        return data
    }
}

func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var diff: UInt8 = 0
    for (left, right) in zip(lhs, rhs) {
        diff |= left ^ right
    }
    return diff == 0
}

func truncateUTF8(_ string: String, maxBytes: Int) -> String {
    var data = Data(string.utf8.prefix(maxBytes))
    while !data.isEmpty, String(bytes: data, encoding: .utf8) == nil {
        data.removeLast()
    }
    let value = String(bytes: data, encoding: .utf8) ?? ""
    return value.isEmpty ? "Mac" : value
}

public enum ByteFormat {
    public static func format(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes < 1_000 {
            return "\(bytes) B"
        }
        if bytes < 1_000_000 {
            return String(format: "%.1f KB", value / 1_000)
        }
        if bytes < 1_000_000_000 {
            return String(format: "%.1f MB", value / 1_000_000)
        }
        return String(format: "%.2f GB", value / 1_000_000_000)
    }
}

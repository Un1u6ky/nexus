import Foundation

/// Minimal DER encoder for a standards-defined X.509 certificate.
/// Cryptographic operations stay in CryptoKit; this type only lays out bytes.
enum ASN1 {
    static func der(tag: UInt8, _ body: Data) -> Data {
        var encoded = Data([tag])
        encoded.append(length(body.count))
        encoded.append(body)
        return encoded
    }

    static func length(_ count: Int) -> Data {
        if count < 0x80 {
            return Data([UInt8(count)])
        }
        var value = count
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func sequence(_ parts: Data...) -> Data {
        der(tag: 0x30, parts.reduce(into: Data()) { $0.append($1) })
    }

    static func integer(_ bytes: Data) -> Data {
        var body = bytes
        while body.count > 1, body.first == 0 {
            body.removeFirst()
        }
        if body.isEmpty {
            body = Data([0])
        }
        if let first = body.first, first >= 0x80 {
            body.insert(0x00, at: 0)
        }
        return der(tag: 0x02, body)
    }

    static func bitString(_ data: Data) -> Data {
        var body = Data([0x00])
        body.append(data)
        return der(tag: 0x03, body)
    }

    static func utf8String(_ string: String) -> Data {
        der(tag: 0x0C, Data(string.utf8))
    }

    static func utcTime(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let text = String(
            format: "%02d%02d%02d%02d%02d%02dZ",
            (parts.year ?? 0) % 100,
            parts.month ?? 1,
            parts.day ?? 1,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0
        )
        return der(tag: 0x17, Data(text.utf8))
    }

    static func oid(_ nodes: [UInt64]) -> Data {
        precondition(nodes.count >= 2)
        var body = Data([UInt8(nodes[0] * 40 + nodes[1])])
        for node in nodes.dropFirst(2) {
            body.append(contentsOf: base128(node))
        }
        return der(tag: 0x06, body)
    }

    static func commonName(_ value: String) -> Data {
        let attribute = sequence(oid([2, 5, 4, 3]), utf8String(value))
        let set = der(tag: 0x31, attribute)
        return sequence(set)
    }

    private static func base128(_ value: UInt64) -> [UInt8] {
        if value == 0 { return [0] }
        var rest = value
        var bytes: [UInt8] = []
        while rest > 0 {
            bytes.insert(UInt8(rest & 0x7F), at: 0)
            rest >>= 7
        }
        for index in 0..<(bytes.count - 1) {
            bytes[index] |= 0x80
        }
        return bytes
    }
}

import Foundation

enum Hex {
    static func encode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func decode(_ string: String) -> Data? {
        let scalars = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scalars.count.isMultiple(of: 2) else { return nil }
        if scalars.isEmpty { return Data() }
        var data = Data()
        data.reserveCapacity(scalars.count / 2)
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let next = scalars.index(index, offsetBy: 2)
            guard let byte = UInt8(scalars[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}

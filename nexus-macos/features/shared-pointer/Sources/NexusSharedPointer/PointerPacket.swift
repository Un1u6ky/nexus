import Foundation

public enum PointerKind: UInt8 {
    case hello = 1
    case enter = 2
    case move = 3
    case button = 4
    case scroll = 5
    case leave = 6
}

public struct PointerPacket: Equatable {
    public static let size = 40
    public static let port: UInt16 = 47621

    public var kind: PointerKind
    public var id: UUID
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var button: UInt8
    public var down: Bool
    public var scroll: Int

    public init(kind: PointerKind, id: UUID, x: Int = 0, y: Int = 0, width: Int = 0, height: Int = 0, button: UInt8 = 0, down: Bool = false, scroll: Int = 0) {
        self.kind = kind
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.button = button
        self.down = down
        self.scroll = scroll
    }

    public func encode() -> Data {
        var bytes = [UInt8](repeating: 0, count: Self.size)
        bytes.replaceSubrange(0..<4, with: [UInt8]("NXSP".utf8))
        bytes[4] = 1
        bytes[5] = kind.rawValue
        bytes[6] = button
        bytes[7] = down ? 1 : 0
        let raw = withUnsafeBytes(of: id.uuid) { Array($0) }
        bytes.replaceSubrange(8..<24, with: raw)
        write(UInt16(clamping: x), at: 24, into: &bytes)
        write(UInt16(clamping: y), at: 26, into: &bytes)
        write(UInt16(clamping: width), at: 28, into: &bytes)
        write(UInt16(clamping: height), at: 30, into: &bytes)
        write(Int16(clamping: scroll), at: 32, into: &bytes)
        return Data(bytes)
    }

    public static func decode(_ data: Data) -> PointerPacket? {
        guard data.count >= size else { return nil }
        let bytes = [UInt8](data.prefix(size))
        guard bytes.prefix(4).elementsEqual([UInt8]("NXSP".utf8)), bytes[4] == 1 else { return nil }
        guard let kind = PointerKind(rawValue: bytes[5]) else { return nil }
        let id = bytes.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 8, as: uuid_t.self)
        }
        return PointerPacket(
            kind: kind,
            id: UUID(uuid: id),
            x: Int(readU16(bytes, 24)),
            y: Int(readU16(bytes, 26)),
            width: Int(readU16(bytes, 28)),
            height: Int(readU16(bytes, 30)),
            button: bytes[6],
            down: bytes[7] == 1,
            scroll: Int(readI16(bytes, 32))
        )
    }
}

private func write(_ value: UInt16, at offset: Int, into bytes: inout [UInt8]) {
    bytes[offset] = UInt8(value >> 8)
    bytes[offset + 1] = UInt8(value & 0xff)
}

private func write(_ value: Int16, at offset: Int, into bytes: inout [UInt8]) {
    write(UInt16(bitPattern: value), at: offset, into: &bytes)
}

private func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
}

private func readI16(_ bytes: [UInt8], _ offset: Int) -> Int16 {
    Int16(bitPattern: readU16(bytes, offset))
}

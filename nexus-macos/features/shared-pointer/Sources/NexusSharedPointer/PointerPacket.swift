import Foundation

public enum PointerKind: UInt8 {
    case hello = 1
    case enter = 2
    case move = 3
    case button = 4
    case scroll = 5
    case leave = 6
    case key = 7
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
        var raw = withUnsafeBytes(of: id.uuid) { Array($0) }
        raw.withUnsafeMutableBufferPointer { idBuffer in
            bytes.withUnsafeMutableBufferPointer { output in
                guard let idPointer = idBuffer.baseAddress, let out = output.baseAddress else { return }
                _ = nexus_pointer_encode(
                    Int32(kind.rawValue),
                    idPointer,
                    pointerInt(x),
                    pointerInt(y),
                    pointerInt(width),
                    pointerInt(height),
                    button,
                    down ? 1 : 0,
                    pointerInt(scroll),
                    out
                )
            }
        }
        return Data(bytes)
    }

    public static func decode(_ data: Data) -> PointerPacket? {
        guard data.count >= size else { return nil }
        var bytes = [UInt8](data.prefix(size))
        var idBytes = [UInt8](repeating: 0, count: 16)
        var kind: Int32 = 0
        var x: Int32 = 0
        var y: Int32 = 0
        var width: Int32 = 0
        var height: Int32 = 0
        var button: UInt8 = 0
        var down: Int32 = 0
        var scroll: Int32 = 0
        let count = bytes.count
        let status = bytes.withUnsafeMutableBufferPointer { input in
            idBytes.withUnsafeMutableBufferPointer { idBuffer in
                guard let bytesPointer = input.baseAddress, let idPointer = idBuffer.baseAddress else { return Int32(4) }
                return nexus_pointer_decode(
                    bytesPointer,
                    count,
                    &kind,
                    idPointer,
                    &x,
                    &y,
                    &width,
                    &height,
                    &button,
                    &down,
                    &scroll
                )
            }
        }
        guard status == 0, let parsed = PointerKind(rawValue: UInt8(kind)), idBytes.count == 16 else { return nil }
        let uuid = idBytes.withUnsafeBytes { raw in
            raw.loadUnaligned(as: uuid_t.self)
        }
        return PointerPacket(
            kind: parsed,
            id: UUID(uuid: uuid),
            x: Int(x),
            y: Int(y),
            width: Int(width),
            height: Int(height),
            button: button,
            down: down == 1,
            scroll: Int(scroll)
        )
    }
}

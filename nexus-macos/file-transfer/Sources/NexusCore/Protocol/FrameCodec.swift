import Foundation

public struct Frame: Equatable, Sendable {
    public var type: MessageType
    public var flags: UInt8
    public var payload: Data

    public init(type: MessageType, flags: UInt8 = 0, payload: Data) {
        self.type = type
        self.flags = flags
        self.payload = payload
    }
}

public enum FrameCodec {
    public static func encode(type: MessageType, flags: UInt8 = 0, payload: Data) throws -> Data {
        let limit = type == .fileChunk ? ProtocolConstants.maxPayload : ProtocolConstants.maxControlPayload
        guard payload.count <= limit else {
            throw ProtocolError.payloadTooLarge(payload.count)
        }
        var frame = Data()
        frame.reserveCapacity(ProtocolConstants.headerLength + payload.count)
        frame.append(ProtocolConstants.magic)
        frame.append(ProtocolConstants.version)
        frame.appendUInt16(type.rawValue)
        frame.append(flags)
        frame.appendUInt32(UInt32(payload.count))
        frame.append(payload)
        return frame
    }

    public static func encode(_ message: ProtocolMessage) throws -> Data {
        let payload = try payload(for: message)
        return try encode(type: message.type, payload: payload)
    }

    public static func decode(_ frame: Frame) throws -> ProtocolMessage {
        try message(type: frame.type, payload: frame.payload)
    }

    static func payload(for message: ProtocolMessage) throws -> Data {
        switch message {
        case .hello(let value):
            return try JSONCoding.encode(value)
        case .pairRequest(let value):
            return try JSONCoding.encode(value)
        case .pairResponse(let value):
            return try JSONCoding.encode(value)
        case .deviceInfo(let value):
            return try JSONCoding.encode(value)
        case .transferRequest(let value):
            return try JSONCoding.encode(value)
        case .transferAccept(let value), .transferReject(let value):
            return try JSONCoding.encode(value)
        case .fileMetadata(let value):
            return try JSONCoding.encode(value)
        case .fileChunk(let chunk):
            return try encodeChunk(chunk)
        case .transferComplete(let value):
            return try JSONCoding.encode(value)
        case .error(let value):
            return try JSONCoding.encode(value)
        case .cancel(let value):
            return try JSONCoding.encode(value)
        }
    }

    static func message(type: MessageType, payload: Data) throws -> ProtocolMessage {
        switch type {
        case .hello:
            return .hello(try JSONCoding.decode(HelloMessage.self, from: payload))
        case .pairRequest:
            return .pairRequest(try JSONCoding.decode(PairRequestMessage.self, from: payload))
        case .pairResponse:
            return .pairResponse(try JSONCoding.decode(PairResponseMessage.self, from: payload))
        case .deviceInfo:
            return .deviceInfo(try JSONCoding.decode(DeviceInfoMessage.self, from: payload))
        case .transferRequest:
            return .transferRequest(try JSONCoding.decode(TransferRequestMessage.self, from: payload))
        case .transferAccept:
            return .transferAccept(try JSONCoding.decode(TransferDecisionMessage.self, from: payload))
        case .transferReject:
            return .transferReject(try JSONCoding.decode(TransferDecisionMessage.self, from: payload))
        case .fileMetadata:
            return .fileMetadata(try JSONCoding.decode(FileMetadataMessage.self, from: payload))
        case .fileChunk:
            return .fileChunk(try decodeChunk(payload))
        case .transferComplete:
            return .transferComplete(try JSONCoding.decode(TransferCompleteMessage.self, from: payload))
        case .error:
            return .error(try JSONCoding.decode(ErrorMessage.self, from: payload))
        case .cancel:
            return .cancel(try JSONCoding.decode(CancelMessage.self, from: payload))
        }
    }

    static func encodeChunk(_ chunk: FileChunk) throws -> Data {
        guard chunk.data.count <= ProtocolConstants.maxChunkData else {
            throw ProtocolError.payloadTooLarge(chunk.data.count)
        }
        var payload = Data()
        payload.append(chunk.transferId.wireBytes)
        payload.appendUInt32(chunk.fileIndex)
        payload.appendUInt64(chunk.offset)
        payload.appendUInt32(UInt32(chunk.data.count))
        payload.append(chunk.data)
        return payload
    }

    static func decodeChunk(_ payload: Data) throws -> FileChunk {
        var reader = BinaryReader(data: payload)
        let idBytes = try reader.take(16)
        guard let transferId = UUID(wireBytes: idBytes) else {
            throw ProtocolError.malformed("chunk id")
        }
        let fileIndex = try reader.uint32()
        let offset = try reader.uint64()
        let length = try reader.uint32()
        let data = try reader.take(Int(length))
        guard reader.remaining == 0 else {
            throw ProtocolError.malformed("chunk trailer")
        }
        guard data.count <= ProtocolConstants.maxChunkData else {
            throw ProtocolError.payloadTooLarge(data.count)
        }
        return FileChunk(transferId: transferId, fileIndex: fileIndex, offset: offset, data: data)
    }
}

public struct FrameReader {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) throws -> [Frame] {
        guard !data.isEmpty else { return [] }
        buffer.append(data)
        var frames: [Frame] = []
        while buffer.count >= ProtocolConstants.headerLength {
            guard buffer.prefix(4) == ProtocolConstants.magic else {
                throw ProtocolError.badMagic
            }
            let version = buffer[buffer.startIndex + 4]
            guard version == ProtocolConstants.version else {
                throw ProtocolError.unsupportedVersion(version)
            }
            let typeValue = buffer.subdata(in: (buffer.startIndex + 5)..<(buffer.startIndex + 7))
                .withUnsafeBytes { UInt16(bigEndian: $0.load(as: UInt16.self)) }
            guard let type = MessageType(rawValue: typeValue) else {
                throw ProtocolError.unexpectedType
            }
            let flags = buffer[buffer.startIndex + 7]
            let lengthValue = buffer.subdata(in: (buffer.startIndex + 8)..<(buffer.startIndex + 12))
                .withUnsafeBytes { UInt32(bigEndian: $0.load(as: UInt32.self)) }
            let length = Int(lengthValue)
            let limit = type == .fileChunk ? ProtocolConstants.maxPayload : ProtocolConstants.maxControlPayload
            guard length <= limit else {
                throw ProtocolError.payloadTooLarge(length)
            }
            let total = ProtocolConstants.headerLength + length
            guard buffer.count >= total else { break }
            let payload = buffer.subdata(in: (buffer.startIndex + ProtocolConstants.headerLength)..<(buffer.startIndex + total))
            buffer.removeFirst(total)
            frames.append(Frame(type: type, flags: flags, payload: payload))
        }
        return frames
    }
}

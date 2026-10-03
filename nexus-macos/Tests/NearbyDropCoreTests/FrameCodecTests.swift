import Foundation
@testable import NearbyDropCore

struct FrameCodecTests {
    func roundTripAndSplitReads() throws {
        let message = ProtocolMessage.error(ErrorMessage(code: "protocol", message: "nope"))
        let encoded = try FrameCodec.encode(message)
        var reader = FrameReader()
        var frames: [Frame] = []
        for byte in encoded {
            frames.append(contentsOf: try reader.append(Data([byte])))
        }
        try expectEqual(frames.count, 1)
        try expectEqual(try FrameCodec.decode(frames[0]), message)
    }

    func twoFramesInOneBuffer() throws {
        let first = try FrameCodec.encode(.cancel(CancelMessage(transferId: UUID().uuidString.lowercased(), reason: "user")))
        let second = try FrameCodec.encode(.error(ErrorMessage(code: "timeout", message: "timed out")))
        var combined = first
        combined.append(second)
        var reader = FrameReader()
        let frames = try reader.append(combined)
        try expectEqual(frames.count, 2)
        try expectEqual(frames[0].type, .cancel)
        try expectEqual(frames[1].type, .error)
    }

    func badMagic() throws {
        var reader = FrameReader()
        var junk = Data("NOPE".utf8)
        junk.append(Data(repeating: 0, count: 8))
        try expectThrows(ProtocolError.badMagic) {
            try reader.append(junk)
        }
    }

    func unsupportedVersion() throws {
        var frame = Data("NX01".utf8)
        frame.append(9)
        frame.append(contentsOf: [0, 11, 0, 0, 0, 0, 0])
        var reader = FrameReader()
        try expectThrows(ProtocolError.unsupportedVersion(9)) {
            try reader.append(frame)
        }
    }

    func oversizedControlPayload() throws {
        var frame = Data("NX01".utf8)
        frame.append(1)
        frame.appendUInt16(MessageType.error.rawValue)
        frame.append(0)
        frame.appendUInt32(UInt32(ProtocolConstants.maxControlPayload + 1))
        var reader = FrameReader()
        try expectThrows(ProtocolError.payloadTooLarge(ProtocolConstants.maxControlPayload + 1)) {
            try reader.append(frame)
        }
    }

    func fileChunkRoundTrip() throws {
        let chunk = FileChunk(transferId: UUID(), fileIndex: 2, offset: 65_536, data: Data(repeating: 7, count: 32))
        let encoded = try FrameCodec.encode(.fileChunk(chunk))
        var reader = FrameReader()
        let frames = try reader.append(encoded)
        try expectEqual(try FrameCodec.decode(frames[0]), .fileChunk(chunk))
    }

    func uuidWireRoundTrip() throws {
        let id = UUID()
        try expectEqual(UUID(wireBytes: id.wireBytes), id)
    }

    func incompleteFrameWaits() throws {
        let encoded = try FrameCodec.encode(.error(ErrorMessage(code: "protocol", message: "x")))
        var reader = FrameReader()
        let partial = try reader.append(encoded.prefix(5))
        try expect(partial.isEmpty)
        let rest = try reader.append(encoded.dropFirst(5))
        try expectEqual(rest.count, 1)
    }
}

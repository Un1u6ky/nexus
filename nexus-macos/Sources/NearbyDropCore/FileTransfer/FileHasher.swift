import CryptoKit
import Foundation

public enum FileHasher {
    public static func sha256(of url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try sha256(fileHandle: handle)
    }

    public static func sha256(fileHandle: FileHandle) throws -> Data {
        var hasher = SHA256()
        while true {
            let chunk = try fileHandle.read(upToCount: ProtocolConstants.maxChunkData) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    public static func sha256(data: Data) -> Data {
        var hasher = SHA256()
        var offset = 0
        while offset < data.count {
            let end = min(offset + ProtocolConstants.maxChunkData, data.count)
            hasher.update(data: data.subdata(in: offset..<end))
            offset = end
        }
        return Data(hasher.finalize())
    }
}

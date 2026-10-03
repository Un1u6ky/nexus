import Foundation

public struct HelloMessage: Codable, Equatable, Sendable {
    public var deviceId: String
    public var deviceName: String
    public var platform: String
    public var protocolVersion: Int
    public var publicKey: String
    public var capabilities: [String]
    public var nonce: String
    public var certificateFingerprint: String
    public var signature: String

    public init(
        deviceId: String,
        deviceName: String,
        platform: String,
        protocolVersion: Int,
        publicKey: String,
        capabilities: [String],
        nonce: String,
        certificateFingerprint: String,
        signature: String
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.protocolVersion = protocolVersion
        self.publicKey = publicKey
        self.capabilities = capabilities
        self.nonce = nonce
        self.certificateFingerprint = certificateFingerprint
        self.signature = signature
    }
}

public struct PairRequestMessage: Codable, Equatable, Sendable {
    public var deviceId: String
    public var nonce: String
    public var signature: String
}

public struct PairResponseMessage: Codable, Equatable, Sendable {
    public var deviceId: String
    public var accepted: Bool
    public var nonce: String
    public var signature: String
}

public struct DeviceInfoMessage: Codable, Equatable, Sendable {
    public var deviceId: String
    public var deviceName: String
    public var platform: String
    public var protocolVersion: Int
    public var publicKey: String
    public var capabilities: [String]
}

public struct TransferRequestMessage: Codable, Equatable, Sendable {
    public var transferId: String
    public var fileCount: Int
    public var totalBytes: Int64
}

public struct TransferDecisionMessage: Codable, Equatable, Sendable {
    public var transferId: String
}

public struct FileMetadataMessage: Codable, Equatable, Sendable {
    public var transferId: String
    public var fileIndex: Int
    public var filename: String
    public var size: Int64
    public var mimeType: String
    public var sha256: String
    public var kind: String
}

public struct TransferCompleteMessage: Codable, Equatable, Sendable {
    public var transferId: String
}

public struct ErrorMessage: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var transferId: String?

    public init(code: String, message: String, transferId: UUID? = nil) {
        self.code = code
        self.message = message
        self.transferId = transferId?.uuidString.lowercased()
    }
}

public struct CancelMessage: Codable, Equatable, Sendable {
    public var transferId: String
    public var reason: String
}

public struct FileChunk: Equatable, Sendable {
    public var transferId: UUID
    public var fileIndex: UInt32
    public var offset: UInt64
    public var data: Data

    public init(transferId: UUID, fileIndex: UInt32, offset: UInt64, data: Data) {
        self.transferId = transferId
        self.fileIndex = fileIndex
        self.offset = offset
        self.data = data
    }
}

public enum ProtocolMessage: Equatable, Sendable {
    case hello(HelloMessage)
    case pairRequest(PairRequestMessage)
    case pairResponse(PairResponseMessage)
    case deviceInfo(DeviceInfoMessage)
    case transferRequest(TransferRequestMessage)
    case transferAccept(TransferDecisionMessage)
    case transferReject(TransferDecisionMessage)
    case fileMetadata(FileMetadataMessage)
    case fileChunk(FileChunk)
    case transferComplete(TransferCompleteMessage)
    case error(ErrorMessage)
    case cancel(CancelMessage)

    public var type: MessageType {
        switch self {
        case .hello: return .hello
        case .pairRequest: return .pairRequest
        case .pairResponse: return .pairResponse
        case .deviceInfo: return .deviceInfo
        case .transferRequest: return .transferRequest
        case .transferAccept: return .transferAccept
        case .transferReject: return .transferReject
        case .fileMetadata: return .fileMetadata
        case .fileChunk: return .fileChunk
        case .transferComplete: return .transferComplete
        case .error: return .error
        case .cancel: return .cancel
        }
    }
}

enum JSONCoding {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= ProtocolConstants.maxControlPayload else {
            throw ProtocolError.payloadTooLarge(data.count)
        }
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= ProtocolConstants.maxControlPayload else {
            throw ProtocolError.payloadTooLarge(data.count)
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ProtocolError.malformed("json")
        }
    }
}

enum WireUUID {
    static func parse(_ string: String) -> UUID? {
        UUID(uuidString: string)
    }
}

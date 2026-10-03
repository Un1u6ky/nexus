import Foundation

public enum ProtocolConstants {
    public static let version: UInt8 = 1
    public static let magic = Data("NX01".utf8)
    public static let headerLength = 12
    public static let maxControlPayload = 64 * 1024
    public static let maxChunkData = 64 * 1024
    public static let chunkHeaderLength = 32
    public static let maxPayload = chunkHeaderLength + maxChunkData
    public static let maxFilesPerTransfer = 64
    public static let maxFileBytes: Int64 = 100 * 1024 * 1024 * 1024
    public static let maxDeviceNameBytes = 64
    public static let serviceType = "_nearbydrop._tcp"
    public static let bleServiceUUID = "6F3C2A91-8B14-4E7D-9A0C-5D1E8F2B4C70"
    public static let bleDeviceInfoUUID = "6F3C2A91-8B14-4E7D-9A0C-5D1E8F2B4C71"
}

public enum MessageType: UInt16, Equatable, Sendable {
    case hello = 1
    case pairRequest = 2
    case pairResponse = 3
    case deviceInfo = 4
    case transferRequest = 5
    case transferAccept = 6
    case transferReject = 7
    case fileMetadata = 8
    case fileChunk = 9
    case transferComplete = 10
    case error = 11
    case cancel = 12
}

public enum Timeouts {
    public static let handshake: TimeInterval = 10
    public static let pairing: TimeInterval = 120
    public static let accept: TimeInterval = 120
    public static let stall: TimeInterval = 30
    public static let verify: TimeInterval = 60
}

public struct Capability: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let fileTransfer = Capability(rawValue: "file-transfer")
    public static let folderTransfer = Capability(rawValue: "folder-transfer")
    public static let clipboard = Capability(rawValue: "clipboard")
    public static let notifications = Capability(rawValue: "notifications")
    public static let remoteControl = Capability(rawValue: "remote-control")
}

public enum CapabilityBits {
    public static let fileTransfer: UInt16 = 1 << 0
    public static let folderTransfer: UInt16 = 1 << 1
    public static let clipboard: UInt16 = 1 << 2
    public static let notifications: UInt16 = 1 << 3
    public static let remoteControl: UInt16 = 1 << 4

    public static func pack(_ capabilities: [Capability]) -> UInt16 {
        var bits: UInt16 = 0
        for capability in capabilities {
            switch capability.rawValue {
            case Capability.fileTransfer.rawValue: bits |= fileTransfer
            case Capability.folderTransfer.rawValue: bits |= folderTransfer
            case Capability.clipboard.rawValue: bits |= clipboard
            case Capability.notifications.rawValue: bits |= notifications
            case Capability.remoteControl.rawValue: bits |= remoteControl
            default: break
            }
        }
        return bits
    }

    public static func unpack(_ bits: UInt16) -> [Capability] {
        var values: [Capability] = []
        if bits & fileTransfer != 0 { values.append(.fileTransfer) }
        if bits & folderTransfer != 0 { values.append(.folderTransfer) }
        if bits & clipboard != 0 { values.append(.clipboard) }
        if bits & notifications != 0 { values.append(.notifications) }
        if bits & remoteControl != 0 { values.append(.remoteControl) }
        return values
    }
}

public enum DevicePlatform: String, Codable, Sendable, CaseIterable {
    case macos
    case windows
    case linux
    case ios
    case android

    public var code: UInt8 {
        switch self {
        case .macos: return 1
        case .windows: return 2
        case .linux: return 3
        case .ios: return 4
        case .android: return 5
        }
    }

    public init?(code: UInt8) {
        switch code {
        case 1: self = .macos
        case 2: self = .windows
        case 3: self = .linux
        case 4: self = .ios
        case 5: self = .android
        default: return nil
        }
    }
}

public enum TransportKind: String, Codable, Sendable, CaseIterable {
    case localNetwork
    case bluetooth
    case internet
}

import Foundation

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

public enum DevicePlatform: String, Codable, Sendable, CaseIterable {
    case macos
    case windows
    case linux
    case ios
    case android
    case web

    public var label: String {
        switch self {
        case .macos: return "Mac"
        case .windows: return "Windows"
        case .linux: return String(localized: "Linux")
        case .ios: return "iOS"
        case .android: return "Android"
        case .web: return "Web"
        }
    }

    public var symbol: String? {
        switch self {
        case .macos: return "laptopcomputer"
        case .windows: return "pc"
        case .ios: return "iphone"
        case .android: return "smartphone"
        case .web: return "globe"
        case .linux: return nil
        }
    }
}

public enum TransportKind: String, Codable, Sendable, CaseIterable {
    case localNetwork
    case direct
    case bluetooth
    case internet
}

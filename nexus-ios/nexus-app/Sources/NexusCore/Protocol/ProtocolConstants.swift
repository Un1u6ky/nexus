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
}

public enum TransportKind: String, Codable, Sendable, CaseIterable {
    case direct
    case localNetwork
    case bluetooth
    case internet
}

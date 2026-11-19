import Foundation

public struct PairingPrompt: Identifiable, Sendable, Equatable {
    public var id: UUID { deviceId }
    public var deviceId: UUID
    public var deviceName: String
    public var platform: String
    public var fingerprintHex: String
    /// Six digits, "123 456". The asking device shows the same code.
    public var code: String

    public init(deviceId: UUID, deviceName: String, platform: String, fingerprintHex: String, code: String = "") {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.fingerprintHex = fingerprintHex
        self.code = code
    }
}

/// This device asked another to pair. Its person compares `code` with the one on the other screen.
public struct PairingCodeNotice: Identifiable, Sendable, Equatable {
    public var id: UUID { deviceId }
    public var deviceId: UUID
    public var deviceName: String
    public var platform: String
    public var code: String

    public init(deviceId: UUID, deviceName: String, platform: String, code: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.code = code
    }
}

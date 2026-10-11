import Foundation

public struct PairingPrompt: Identifiable, Sendable, Equatable {
    public var id: UUID { deviceId }
    public var deviceId: UUID
    public var deviceName: String
    public var platform: String
    public var fingerprintHex: String

    public init(deviceId: UUID, deviceName: String, platform: String, fingerprintHex: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.fingerprintHex = fingerprintHex
    }
}

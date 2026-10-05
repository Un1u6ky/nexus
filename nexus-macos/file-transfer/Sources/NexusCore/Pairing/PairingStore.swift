import Foundation

public enum TrustState: String, Codable, Sendable, Equatable {
    case unknown
    case trusted
    case blocked
}

public struct TrustedDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID { deviceId }
    public var deviceId: UUID
    public var deviceName: String
    public var platform: DevicePlatform
    public var publicKeyFingerprint: Data
    public var certificateFingerprint: Data
    public var state: TrustState
    public var updatedAt: Date

    public init(
        deviceId: UUID,
        deviceName: String,
        platform: DevicePlatform,
        publicKeyFingerprint: Data,
        certificateFingerprint: Data,
        state: TrustState,
        updatedAt: Date = Date()
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.publicKeyFingerprint = publicKeyFingerprint
        self.certificateFingerprint = certificateFingerprint
        self.state = state
        self.updatedAt = updatedAt
    }
}

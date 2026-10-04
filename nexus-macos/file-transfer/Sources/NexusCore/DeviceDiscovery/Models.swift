import Foundation

public struct LANService: Equatable, Sendable {
    public var name: String
    public var type: String
    public var domain: String
    public var host: String?
    public var port: UInt16?

    public init(name: String, type: String, domain: String, host: String? = nil, port: UInt16? = nil) {
        self.name = name
        self.type = type
        self.domain = domain
        self.host = host
        self.port = port
    }
}

public struct NearbyDevice: Identifiable, Equatable, Sendable {
    public var id: UUID { deviceId }
    public var deviceId: UUID
    public var deviceName: String
    public var platform: DevicePlatform
    public var protocolVersion: Int
    public var publicKeyX963: Data
    public var capabilities: [Capability]
    public var transports: Set<TransportKind>
    public var lanService: LANService?
    public var rssi: Int?
    public var trust: TrustState
    public var lastSeen: Date
    public var online: Bool
    public var tunnelReady: Bool

    public var canSendFiles: Bool {
        let files = capabilities.contains(.fileTransfer)
        let lan = transports.contains(.localNetwork) && lanService?.host?.isEmpty == false && (lanService?.port ?? 0) != 0
        let tunnel = transports.contains(.bluetooth) && tunnelReady
        return trust != .blocked && online && files && (lan || tunnel)
    }

    public init(
        deviceId: UUID,
        deviceName: String,
        platform: DevicePlatform,
        protocolVersion: Int,
        publicKeyX963: Data,
        capabilities: [Capability],
        transports: Set<TransportKind>,
        lanService: LANService? = nil,
        rssi: Int? = nil,
        trust: TrustState = .unknown,
        lastSeen: Date = Date(),
        online: Bool = true,
        tunnelReady: Bool = false
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.protocolVersion = protocolVersion
        self.publicKeyX963 = publicKeyX963
        self.capabilities = capabilities
        self.transports = transports
        self.lanService = lanService
        self.rssi = rssi
        self.trust = trust
        self.lastSeen = lastSeen
        self.online = online
        self.tunnelReady = tunnelReady
    }
}

struct DiscoveredPeer: Equatable {
    var deviceId: UUID
    var deviceName: String
    var platform: DevicePlatform
    var protocolVersion: Int
    var publicKeyX963: Data
    var capabilities: [Capability]
    var transports: Set<TransportKind>
    var lanService: LANService?
    var rssi: Int?
    var lastSeen: Date
}

public enum TransportSelector {
    public static func select(_ device: NearbyDevice) -> TransportKind? {
        if device.transports.contains(.localNetwork), device.lanService != nil {
            return .localNetwork
        }
        return nil
    }
}

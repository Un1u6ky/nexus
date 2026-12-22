import Foundation

/// Which permissions a paired browser has. The native window shows them as switches; only the computer's owner can change them.
public struct NexusWebPermissions: Codable, Equatable, Sendable {
    public var deviceInfo: Bool
    public var files: Bool
    public var clipboard: Bool
    public var handoff: Bool
    public var screen: Bool
    public var remoteInput: Bool
    public var media: Bool
    public var notifications: Bool
    public var deviceControl: Bool

    public init(deviceInfo: Bool = true, files: Bool = false, clipboard: Bool = false, handoff: Bool = false, screen: Bool = false, remoteInput: Bool = false, media: Bool = false, notifications: Bool = false, deviceControl: Bool = false) {
        self.deviceInfo = deviceInfo
        self.files = files
        self.clipboard = clipboard
        self.handoff = handoff
        self.screen = screen
        self.remoteInput = remoteInput
        self.media = media
        self.notifications = notifications
        self.deviceControl = deviceControl
    }

    public enum Name: String, CaseIterable, Sendable {
        case deviceInfo = "device-info"
        case files = "files"
        case clipboard = "clipboard"
        case handoff = "handoff"
        case screen = "screen"
        case remoteInput = "remote-input"
        case media = "media"
        case notifications = "notifications"
        case deviceControl = "device-control"

        /// English label; the window translates it.
        public var title: String {
            switch self {
            case .deviceInfo: "Device name and capabilities"
            case .files: "Files"
            case .clipboard: "Clipboard"
            case .handoff: "Handoff"
            case .screen: "Screen"
            case .remoteInput: "Mouse and keyboard"
            case .media: "Camera and microphone"
            case .notifications: "Notifications"
            case .deviceControl: "Device control"
            }
        }

        public func allows(_ permissions: NexusWebPermissions) -> Bool {
            switch self {
            case .deviceInfo: permissions.deviceInfo
            case .files: permissions.files
            case .clipboard: permissions.clipboard
            case .handoff: permissions.handoff
            case .screen: permissions.screen
            case .remoteInput: permissions.remoteInput
            case .media: permissions.media
            case .notifications: permissions.notifications
            case .deviceControl: permissions.deviceControl
            }
        }

        public func set(_ allowed: Bool, in permissions: inout NexusWebPermissions) {
            switch self {
            case .deviceInfo: permissions.deviceInfo = allowed
            case .files: permissions.files = allowed
            case .clipboard: permissions.clipboard = allowed
            case .handoff: permissions.handoff = allowed
            case .screen: permissions.screen = allowed
            case .remoteInput: permissions.remoteInput = allowed
            case .media: permissions.media = allowed
            case .notifications: permissions.notifications = allowed
            case .deviceControl: permissions.deviceControl = allowed
            }
        }
    }
}

public struct NexusWebBrowser: Codable, Identifiable, Equatable, Sendable {
    public var deviceId: UUID
    public var name: String
    public var platform: String
    public var connected: Bool
    public var activeSessions: Int
    public var createdUnix: UInt64
    public var lastSeenUnix: UInt64
    public var permissions: NexusWebPermissions

    public var id: UUID { deviceId }

    public init(deviceId: UUID, name: String, platform: String = "web", connected: Bool, activeSessions: Int, createdUnix: UInt64 = 0, lastSeenUnix: UInt64 = 0, permissions: NexusWebPermissions = NexusWebPermissions()) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.connected = connected
        self.activeSessions = activeSessions
        self.createdUnix = createdUnix
        self.lastSeenUnix = lastSeenUnix
        self.permissions = permissions
    }
}

/// What browsers are doing with this computer now, and counters for the native panel.
public struct NexusWebActivity: Codable, Equatable, Sendable {
    public var screen: Bool
    public var screenViewers: Int
    public var screenFps: Int
    public var screenFrames: UInt64
    public var screenDropped: UInt64
    public var input: Bool
    public var inputDropped: UInt64
    public var camera: Bool
    public var microphone: Bool
    public var sound: Bool
    public var mediaAudioBlocks: UInt64
    public var mediaVideoFrames: UInt64
    public var mediaVideoDropped: UInt64

    public init(screen: Bool = false, screenViewers: Int = 0, screenFps: Int = 0, screenFrames: UInt64 = 0, screenDropped: UInt64 = 0, input: Bool = false, inputDropped: UInt64 = 0, camera: Bool = false, microphone: Bool = false, sound: Bool = false, mediaAudioBlocks: UInt64 = 0, mediaVideoFrames: UInt64 = 0, mediaVideoDropped: UInt64 = 0) {
        self.screen = screen
        self.screenViewers = screenViewers
        self.screenFps = screenFps
        self.screenFrames = screenFrames
        self.screenDropped = screenDropped
        self.input = input
        self.inputDropped = inputDropped
        self.camera = camera
        self.microphone = microphone
        self.sound = sound
        self.mediaAudioBlocks = mediaAudioBlocks
        self.mediaVideoFrames = mediaVideoFrames
        self.mediaVideoDropped = mediaVideoDropped
    }
}

/// The local Nexus Web server as the core describes it: whether it runs, its addresses, the one-time pairing code,
/// and the browsers trusted on this computer.
public struct NexusWebStatus: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var preferred: Bool
    public var url: String
    public var urls: [String]
    public var bootstrapUrl: String
    public var httpsPort: UInt16
    public var bootstrapPort: UInt16
    public var pairingCode: String
    public var pairingCodeExpiresUnix: UInt64
    public var qrSvg: String
    public var qrMatrix: [String]
    public var certificateFingerprint: String
    public var hostname: String
    public var browsers: [NexusWebBrowser]
    public var activity: NexusWebActivity?

    public static let disabled = NexusWebStatus(
        enabled: false, preferred: false, url: "", urls: [], bootstrapUrl: "", httpsPort: 0, bootstrapPort: 0,
        pairingCode: "", pairingCodeExpiresUnix: 0, qrSvg: "", qrMatrix: [], certificateFingerprint: "", hostname: "", browsers: []
    )

    public init(enabled: Bool, preferred: Bool, url: String, urls: [String], bootstrapUrl: String, httpsPort: UInt16, bootstrapPort: UInt16, pairingCode: String, pairingCodeExpiresUnix: UInt64, qrSvg: String, qrMatrix: [String], certificateFingerprint: String, hostname: String, browsers: [NexusWebBrowser], activity: NexusWebActivity? = nil) {
        self.enabled = enabled
        self.preferred = preferred
        self.url = url
        self.urls = urls
        self.bootstrapUrl = bootstrapUrl
        self.httpsPort = httpsPort
        self.bootstrapPort = bootstrapPort
        self.pairingCode = pairingCode
        self.pairingCodeExpiresUnix = pairingCodeExpiresUnix
        self.qrSvg = qrSvg
        self.qrMatrix = qrMatrix
        self.certificateFingerprint = certificateFingerprint
        self.hostname = hostname
        self.browsers = browsers
        self.activity = activity
    }

    public var pairingCodeExpiry: Date {
        Date(timeIntervalSince1970: TimeInterval(pairingCodeExpiresUnix))
    }
}

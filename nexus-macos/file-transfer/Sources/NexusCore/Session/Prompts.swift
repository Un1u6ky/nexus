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

public struct IncomingFile: Identifiable, Sendable, Equatable {
    public var id: Int { index }
    public var index: Int
    public var filename: String
    public var size: Int64
    public var mimeType: String

    public init(index: Int, filename: String, size: Int64, mimeType: String) {
        self.index = index
        self.filename = filename
        self.size = size
        self.mimeType = mimeType
    }
}

public struct IncomingOffer: Identifiable, Sendable, Equatable {
    public var id: UUID { transferId }
    public var transferId: UUID
    public var peerName: String
    public var peerId: UUID
    public var files: [IncomingFile]

    public init(transferId: UUID, peerName: String, peerId: UUID, files: [IncomingFile]) {
        self.transferId = transferId
        self.peerName = peerName
        self.peerId = peerId
        self.files = files
    }
}

public struct IncomingDecision: Sendable {
    public var accepted: Bool
    public var directory: URL?

    public init(accepted: Bool, directory: URL?) {
        self.accepted = accepted
        self.directory = directory
    }
}

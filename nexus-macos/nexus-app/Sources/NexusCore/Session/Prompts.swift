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

/// Pairing requests that wait for Allow or Reject. One shows at a time; the next comes up once it is answered,
/// closed, or withdrawn. Before, a second request took the place of the first, which then waited unanswered until
/// the other device gave up.
public struct PairingLine: Sendable, Equatable {
    public private(set) var shown: PairingPrompt?
    public private(set) var waiting: [PairingPrompt] = []

    public init() {}

    /// A repeat from the same device replaces its request and keeps its place.
    public mutating func add(_ prompt: PairingPrompt) {
        if shown?.deviceId == prompt.deviceId {
            shown = prompt
        } else if let index = waiting.firstIndex(where: { $0.deviceId == prompt.deviceId }) {
            waiting[index] = prompt
        } else if shown == nil {
            shown = prompt
        } else {
            waiting.append(prompt)
        }
    }

    /// The request is answered, closed, or withdrawn. If it was the one on screen, the next one shows.
    public mutating func drop(_ deviceId: UUID) {
        waiting.removeAll { $0.deviceId == deviceId }
        if shown?.deviceId == deviceId {
            shown = waiting.isEmpty ? nil : waiting.removeFirst()
        }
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

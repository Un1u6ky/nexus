public struct HeadsetPhone: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum HeadsetCommand: Codable, Sendable {
    case refresh, connect(String), answer, end, mute(Bool), hold, tone(String)
}

public struct HeadsetState: Codable, Equatable, Sendable {
    public enum Link: Codable, Equatable, Sendable { case idle, connecting, connected, failed }
    public enum Call: Codable, Equatable, Sendable { case idle, incoming, outgoing, active, held }
    public var phones: [HeadsetPhone] = []
    public var link: Link = .idle
    public var call: Call = .idle
    public var caller = ""
    public var callerNumber = ""
    public var audio = false
    public var muted = false
    public var canHold = false
    public var audioFailed = false

    public init(
        phones: [HeadsetPhone] = [],
        link: Link = .idle,
        call: Call = .idle,
        caller: String = "",
        callerNumber: String = "",
        audio: Bool = false,
        muted: Bool = false,
        canHold: Bool = false,
        audioFailed: Bool = false
    ) {
        self.phones = phones
        self.link = link
        self.call = call
        self.caller = caller
        self.callerNumber = callerNumber
        self.audio = audio
        self.muted = muted
        self.canHold = canHold
        self.audioFailed = audioFailed
    }
}

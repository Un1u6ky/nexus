import Foundation

// Feature messages (NXS1 FEATURE_MESSAGE, 0x0401). The Rust core checks every message against the same
// schema before it sends or delivers it, see nexus-core/docs/protocol.md. This file is the same on Mac
// and iPhone: nexus-macos/nexus-app/Sources/NexusCore/Protocol and nexus-ios/nexus-app/Sources/NexusCore/Protocol.

public enum FeatureName {
    public static let handoff = "handoff"
    public static let notifications = "notifications"
    public static let calls = "calls"
    public static let messages = "messages"
    public static let deviceControl = "device-control"
    public static let mediaControl = "media-control"
    public static let presence = "presence"
    public static let photos = "photos"
    public static let contacts = "contacts"
    public static let calendar = "calendar"
    /// A phone as the trackpad and keyboard of a computer.
    public static let remoteInput = "remote-input"
    /// The sound stream from a computer to a phone. Its own TLS connection, not a feature message.
    public static let mediaStreaming = "media-streaming"
    public static let quietMode = "quiet-mode"
}

public struct FeatureEnvelope: Codable, Equatable, Sendable {
    public var feature: String
    public var kind: String
    public var requestId: String?

    public init(feature: String, kind: String, requestId: String?) {
        self.feature = feature
        self.kind = kind
        self.requestId = requestId
    }
}

public enum FeatureWire {
    public static func encode<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public static func envelope(_ json: String) -> FeatureEnvelope? {
        decode(FeatureEnvelope.self, json)
    }

    /// A short random id that ties a reply to its request.
    public static func requestId() -> String {
        String(UUID().uuidString.prefix(12)).lowercased()
    }

    public static func now() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince1970))
    }
}

// MARK: Activity handoff

/// Opens a link, or shows a piece of text, on the other device. Only http, https, mailto, tel, and sms links.
public struct HandoffOpen: Codable, Equatable, Sendable {
    public var feature = FeatureName.handoff
    public var kind = "open"
    public var url: String?
    public var text: String?

    public init(url: String) { self.url = url }
    public init(text: String) { self.text = text }

    public static let schemes = ["http", "https", "mailto", "tel", "sms"]

    /// A link the other side will open, or nil when the text is not one. A bare host gets https.
    public static func link(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" "), !trimmed.contains("\n"), trimmed.utf8.count <= 8192 else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            return schemes.contains(scheme) && (url.host != nil || scheme == "mailto" || scheme == "tel" || scheme == "sms") ? url : nil
        }
        if trimmed.contains("."), let url = URL(string: "https://" + trimmed), url.host?.contains(".") == true {
            return url
        }
        return nil
    }
}

// MARK: Notifications

public struct NotificationPost: Codable, Equatable, Sendable, Identifiable {
    public var feature = FeatureName.notifications
    public var kind = "post"
    public var id: String
    public var app: String
    public var title: String
    public var body: String
    public var time: UInt64
    /// The phone can answer this notification with text (an Android app's reply action).
    public var reply: Bool?

    public init(id: String = FeatureWire.requestId(), app: String, title: String, body: String, time: UInt64 = FeatureWire.now(), reply: Bool? = nil) {
        self.id = id
        self.app = String(app.prefix(128))
        self.title = String(title.prefix(256))
        self.body = String(body.prefix(4096))
        self.time = time
        self.reply = reply
    }
}

public struct NotificationDismiss: Codable, Equatable, Sendable {
    public var feature = FeatureName.notifications
    public var kind = "dismiss"
    public var id: String

    public init(id: String) { self.id = id }
}

/// A computer answers a phone's notification: the phone hands the text to the app's own reply field.
public struct NotificationReply: Codable, Equatable, Sendable {
    public var feature = FeatureName.notifications
    public var kind = "reply"
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        var cut = text
        while cut.utf8.count > 4096 { cut.removeLast() }
        self.text = cut
    }
}

// MARK: Calls and messages

/// Asks a phone to show its own Call prompt for this number. The person taps Call on the phone.
public struct CallDial: Codable, Equatable, Sendable {
    public var feature = FeatureName.calls
    public var kind = "dial"
    public var number: String
    public var name: String?

    public init(number: String, name: String? = nil) {
        self.number = number
        self.name = name
    }

    /// Keeps the characters a phone dialer understands, or nil when no digit is left.
    public static func clean(_ text: String) -> String? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["tel://", "tel:", "sms://", "sms:"] where raw.lowercased().hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count))
        }
        raw = raw.removingPercentEncoding ?? raw
        if let query = raw.firstIndex(of: "?") { raw = String(raw[..<query]) }
        let kept = raw.filter { $0.isASCII && ($0.isNumber || " +-().*#,;".contains($0)) }
        let trimmed = kept.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains(where: \.isNumber), trimmed.count <= 64 else { return nil }
        return trimmed
    }
}

/// Asks a phone to open its message composer with these recipients and this text. The person taps Send.
public struct MessageCompose: Codable, Equatable, Sendable {
    public var feature = FeatureName.messages
    public var kind = "compose"
    public var recipients: [String]
    public var body: String

    public init(recipients: [String], body: String) {
        self.recipients = Array(recipients.prefix(20))
        self.body = String(body.prefix(4096))
    }
}

// MARK: Device control and media control

/// A command from a phone used as a remote. `feature` is device-control or media-control.
public struct ControlCommand: Codable, Equatable, Sendable {
    public var feature: String
    public var kind = "command"
    public var action: String
    public var value: Double?

    public init(feature: String, action: String, value: Double? = nil) {
        self.feature = feature
        self.action = action
        self.value = value
    }

    public static let deviceActions = ["lock", "sleep", "display-sleep", "shutdown", "volume-up", "volume-down", "mute", "set-volume"]
    public static let mediaActions = ["play-pause", "next", "previous"]
}

public struct ControlStateRequest: Codable, Equatable, Sendable {
    public var feature = FeatureName.deviceControl
    public var kind = "state-request"

    public init() {}
}

/// What the controlled computer can do now, and its volume from 0 to 1.
public struct ControlState: Codable, Equatable, Sendable {
    public var feature = FeatureName.deviceControl
    public var kind = "state"
    public var volume: Double?
    public var muted: Bool?
    public var actions: [String]

    public init(volume: Double?, muted: Bool?, actions: [String]) {
        self.volume = volume.map { min(1, max(0, $0)) }
        self.muted = muted
        self.actions = actions
    }
}

// MARK: Remote input (a phone as the mouse and keyboard of a computer)

/// One message from a phone used as a trackpad. `kind` says which fields matter:
/// `move` and `scroll` carry `dx` and `dy`, `button` carries `button` and `down`, `click` carries `button`
/// and `count`, `text` carries `text`, `key` carries `key`; `release` and `state-request` carry nothing.
/// A move is in points the phone already accelerated. A scroll is in pixels: a positive `dy` goes on down
/// the page and a positive `dx` goes on to the right, whatever way the person likes to scroll.
public struct InputMessage: Codable, Equatable, Sendable {
    public var feature = FeatureName.remoteInput
    public var kind: String
    public var dx: Double?
    public var dy: Double?
    public var button: String?
    public var down: Bool?
    public var count: Int?
    public var text: String?
    public var key: String?
    public var direction: SpaceDirection?
    public var action: WindowSwitchAction?
    public var scale: Double?

    public init(kind: String, dx: Double? = nil, dy: Double? = nil, button: String? = nil, down: Bool? = nil, count: Int? = nil, text: String? = nil, key: String? = nil) {
        self.kind = kind
        self.dx = dx
        self.dy = dy
        self.button = button
        self.down = down
        self.count = count
        self.text = text
        self.key = key
    }

    public static func move(_ dx: Double, _ dy: Double) -> InputMessage { InputMessage(kind: "move", dx: clampStep(dx), dy: clampStep(dy)) }
    public static func scroll(_ dx: Double, _ dy: Double) -> InputMessage { InputMessage(kind: "scroll", dx: clampStep(dx), dy: clampStep(dy)) }
    public static func button(_ button: InputButton, down: Bool) -> InputMessage { InputMessage(kind: "button", button: button.rawValue, down: down) }
    public static func click(_ button: InputButton, count: Int = 1) -> InputMessage { InputMessage(kind: "click", button: button.rawValue, count: min(2, max(1, count))) }
    public static func key(_ key: InputKey) -> InputMessage { InputMessage(kind: "key", key: key.rawValue) }
    public static func space(_ direction: SpaceDirection) -> InputMessage {
        var event = InputMessage(kind: "space")
        event.direction = direction
        return event
    }
    public static func magnify(scale: Double) -> InputMessage {
        var event = InputMessage(kind: "magnify")
        event.scale = scale
        return event
    }
    public static func windowSwitch(_ action: WindowSwitchAction) -> InputMessage {
        var event = InputMessage(kind: "window-switch")
        event.action = action
        return event
    }
    public static let magnifyEnd = InputMessage(kind: "magnify-end")
    public static let release = InputMessage(kind: "release")
    public static let stateRequest = InputMessage(kind: "state-request")

    /// The largest step or scroll in one message. The core refuses anything bigger.
    public static let maxStep = 4000.0
    /// The most UTF-8 bytes of text in one message. The core refuses anything longer.
    public static let maxText = 1024
    public static let actions = ["move", "button", "click", "scroll", "text", "key"]

    static func clampStep(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(maxStep, max(-maxStep, (value * 100).rounded() / 100))
    }

    /// Typed text as messages: a line break is Enter, control characters are dropped, and long text is cut
    /// at character boundaries so each piece fits.
    public static func typing(_ text: String) -> [InputMessage] {
        var out: [InputMessage] = []
        var piece = ""
        func flush() {
            if !piece.isEmpty { out.append(InputMessage(kind: "text", text: piece)) }
            piece = ""
        }
        for character in text {
            if character == "\n" || character == "\r\n" || character == "\r" {
                flush()
                out.append(.key(.enter))
                continue
            }
            let size = String(character).utf8.count
            if piece.utf8.count + size > maxText { flush() }
            for scalar in character.unicodeScalars {
                // Match Rust char::is_control. Format scalars such as emoji joiners are printable text.
                if scalar.properties.generalCategory == .control { continue }
                if piece.utf8.count + scalar.utf8.count > maxText { flush() }
                piece.unicodeScalars.append(scalar)
            }
        }
        flush()
        return out
    }
}

public enum SpaceDirection: String, Codable, Sendable {
    case previous, next
}

public enum WindowSwitchAction: String, Codable, Sendable {
    case next, previous, hold, commit, cancel
}

public enum InputButton: String, Codable, Sendable, CaseIterable {
    case left, right, middle

    /// The other side for a left-handed mouse; the middle stays.
    public func swapped(_ swap: Bool) -> InputButton {
        guard swap else { return self }
        switch self {
        case .left: return .right
        case .right: return .left
        case .middle: return .middle
        }
    }
}

/// The only keys a phone presses: no shortcuts.
public enum InputKey: String, Codable, Sendable {
    case enter, backspace
}

/// Whether a computer takes input from this phone now, and which kinds.
public struct InputState: Codable, Equatable, Sendable {
    public var feature = FeatureName.remoteInput
    public var kind = "state"
    public var enabled: Bool
    public var spaces: Bool?
    public var magnify: Bool?
    public var windowSwitcher: Bool?
    public var actions: [String]

    public init(enabled: Bool, actions: [String], spaces: Bool? = nil, magnify: Bool? = nil, windowSwitcher: Bool? = nil) {
        self.spaces = spaces
        self.magnify = magnify
        self.windowSwitcher = windowSwitcher
        self.enabled = enabled
        self.actions = actions
    }
}

// MARK: Presence

public enum PresenceKind: String, Codable, Sendable, CaseIterable {
    case active, idle, locked, background

    public var label: String {
        switch self {
        case .active: return String(localized: "Active")
        case .idle: return String(localized: "Idle")
        case .locked: return String(localized: "Locked")
        case .background: return String(localized: "In background")
        }
    }
}

public struct PresenceState: Codable, Equatable, Sendable {
    public var feature = FeatureName.presence
    public var kind = "state"
    public var state: PresenceKind
    public var since: UInt64

    public init(state: PresenceKind, since: UInt64 = FeatureWire.now()) {
        self.state = state
        self.since = since
    }
}

// MARK: Lists: photos and contacts

public struct ListRequest: Codable, Equatable, Sendable {
    public var feature: String
    public var kind = "list"
    public var requestId: String
    public var offset: Int
    public var limit: Int
    public var query: String?

    public init(feature: String, requestId: String = FeatureWire.requestId(), offset: Int, limit: Int, query: String? = nil) {
        self.feature = feature
        self.requestId = requestId
        self.offset = max(0, offset)
        self.limit = min(200, max(1, limit))
        self.query = query
    }
}

public struct PhotoItem: Codable, Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var created: UInt64
    /// photo, video, or live
    public var kind: String
    public var w: Int
    public var h: Int
    public var duration: Double?

    public init(id: String, created: UInt64, kind: String, w: Int, h: Int, duration: Double? = nil) {
        self.id = id
        self.created = created
        self.kind = kind
        self.w = w
        self.h = h
        self.duration = duration
    }
}

public struct PhotoItems: Codable, Equatable, Sendable {
    public var feature = FeatureName.photos
    public var kind = "items"
    public var requestId: String
    public var total: Int
    public var offset: Int
    public var items: [PhotoItem]

    public init(requestId: String, total: Int, offset: Int, items: [PhotoItem]) {
        self.requestId = requestId
        self.total = total
        self.offset = offset
        self.items = items
    }
}

/// Asks for thumbnails (`thumbs`) or the original files (`fetch`) of these photos.
public struct PhotoIdsRequest: Codable, Equatable, Sendable {
    public var feature = FeatureName.photos
    public var kind: String
    public var requestId: String
    public var ids: [String]

    public init(kind: String, requestId: String = FeatureWire.requestId(), ids: [String]) {
        self.kind = kind
        self.requestId = requestId
        self.ids = Array(ids.prefix(60))
    }
}

/// One thumbnail: a JPEG of at most 40 000 bytes, in base64.
public struct PhotoThumb: Codable, Equatable, Sendable {
    public var feature = FeatureName.photos
    public var kind = "thumb"
    public var requestId: String
    public var id: String
    public var jpeg: String

    public init(requestId: String, id: String, jpeg: Data) {
        self.requestId = requestId
        self.id = id
        self.jpeg = jpeg.base64EncodedString()
    }

    public static let maxBytes = 40_000
}

public struct Labelled: Codable, Equatable, Sendable, Hashable {
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = String(label.prefix(64))
        self.value = String(value.prefix(256))
    }
}

public struct ContactItem: Codable, Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var org: String?
    public var phones: [Labelled]
    public var emails: [Labelled]

    public init(id: String, name: String, org: String?, phones: [Labelled], emails: [Labelled]) {
        self.id = id
        self.name = String(name.prefix(256))
        self.org = org.map { String($0.prefix(256)) }
        self.phones = Array(phones.prefix(16))
        self.emails = Array(emails.prefix(16))
    }
}

public struct ContactItems: Codable, Equatable, Sendable {
    public var feature = FeatureName.contacts
    public var kind = "items"
    public var requestId: String
    public var total: Int
    public var offset: Int
    public var items: [ContactItem]

    public init(requestId: String, total: Int, offset: Int, items: [ContactItem]) {
        self.requestId = requestId
        self.total = total
        self.offset = offset
        self.items = items
    }
}

// MARK: Calendar

public struct CalendarRequest: Codable, Equatable, Sendable {
    public var feature = FeatureName.calendar
    public var kind = "list"
    public var requestId: String
    public var from: UInt64
    public var to: UInt64

    public init(requestId: String = FeatureWire.requestId(), from: Date, days: Int) {
        self.requestId = requestId
        self.from = UInt64(max(0, from.timeIntervalSince1970))
        self.to = self.from + UInt64(min(62, max(1, days))) * 86_400
    }
}

public struct CalendarEvent: Codable, Equatable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var start: UInt64
    public var end: UInt64
    public var allDay: Bool
    public var location: String?
    public var calendar: String?
    /// The calendar colour as #RRGGBB.
    public var color: String?

    public init(id: String, title: String, start: UInt64, end: UInt64, allDay: Bool, location: String?, calendar: String?, color: String?) {
        self.id = String(id.prefix(128))
        self.title = String(title.prefix(512))
        self.start = start
        self.end = max(start, end)
        self.allDay = allDay
        self.location = location.map { String($0.prefix(256)) }
        self.calendar = calendar.map { String($0.prefix(128)) }
        self.color = color
    }
}

public struct CalendarItems: Codable, Equatable, Sendable {
    public var feature = FeatureName.calendar
    public var kind = "items"
    public var requestId: String
    public var items: [CalendarEvent]
    /// All events of the request. A busy range comes in several replies; the reader adds them up to this.
    public var total: Int?

    public init(requestId: String, items: [CalendarEvent], total: Int? = nil) {
        self.requestId = requestId
        self.items = Array(items.prefix(500))
        self.total = total
    }
}

// MARK: Errors

/// The answer when a request cannot be served: the feature is off, the permission is missing, or this
/// device does not share it.
public struct FeatureError: Codable, Equatable, Sendable {
    public var feature: String
    public var kind = "error"
    public var requestId: String?
    public var reason: String

    public init(feature: String, requestId: String?, reason: String) {
        self.feature = feature
        self.requestId = requestId
        self.reason = String(reason.prefix(512))
    }
}

/// Splits a list of encoded items into pages that each fit in one 64 KiB frame with room to spare.
public enum FeaturePaging {
    public static let frameBudget = 56_000

    public static func pages<T: Encodable>(_ items: [T], limit: Int = 200) -> [[T]] {
        var pages: [[T]] = []
        var current: [T] = []
        var size = 0
        for item in items {
            let bytes = FeatureWire.encode(item)?.utf8.count ?? 0
            if !current.isEmpty && (size + bytes > frameBudget || current.count >= limit) {
                pages.append(current)
                current = []
                size = 0
            }
            current.append(item)
            size += bytes + 1
        }
        if !current.isEmpty || pages.isEmpty { pages.append(current) }
        return pages
    }
}

/// A trusted device a feature page can talk to.
public struct FeaturePeer: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var platform: DevicePlatform
    public var online: Bool

    public init(id: UUID, name: String, platform: DevicePlatform, online: Bool = true) {
        self.id = id
        self.name = name
        self.platform = platform
        self.online = online
    }

    public var isPhone: Bool { platform == .ios || platform == .android }
}

// MARK: Find device over Bluetooth

/// Find packets that centrals nearby write, put together from their pieces: at most one packet's bytes per central
/// and a few centrals, since anyone in range can write before any pairing.
public enum FindWrites {
    public enum Outcome: Equatable, Sendable {
        /// Past the packet, or a gap before it: the write is refused and the central starts again.
        case refused
        case waiting
        case packet(Data)
    }

    public static let senders = 8

    public static func write(_ parts: inout [UUID: Data], central: UUID, offset: Int, value: Data, size: Int) -> Outcome {
        var packet = offset == 0 ? Data() : (parts[central] ?? Data())
        let end = offset + value.count
        guard offset >= 0, offset <= packet.count, end <= size else {
            parts[central] = nil
            return .refused
        }
        if packet.count < end {
            packet.append(Data(repeating: 0, count: end - packet.count))
        }
        packet.replaceSubrange(offset..<end, with: value)
        if packet.count == size {
            parts[central] = nil
            return .packet(packet)
        }
        parts[central] = packet
        if parts.count > senders, let other = parts.keys.first(where: { $0 != central }) {
            parts[other] = nil
        }
        return .waiting
    }
}

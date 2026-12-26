import Foundation

/// One instance per feature and trusted phone. Neither replies nor timers cross sessions.
@MainActor
public final class PhoneChannel {
    /// A request that has no reply after this long is reported as unanswered.
    public static let requestTimeout: TimeInterval = 15

    public let extended: Bool
    /// Sends one validated feature message to this phone. Returns false when it was not sent.
    public var send: ((String) -> Bool)?
    /// A short phone banner title, or nil to take it away.
    public var banner: ((String?) -> Void)?
    public var timeout: ((String, String) -> Void)?
    private var pending: [String: (kind: String, deadline: Date)] = [:]
    private let file: URL

    public init(directory: URL, id: UUID, feature: String, extended: Bool) {
        self.extended = extended
        file = Self.path(directory, id, feature)
    }

    private static func path(_ directory: URL, _ id: UUID, _ feature: String) -> URL {
        directory.appendingPathComponent("Phone", isDirectory: true)
            .appendingPathComponent("\(id.uuidString)-\(feature).json")
    }

    public static func remove(_ directory: URL, _ id: UUID) {
        for feature in [FeatureName.calls, FeatureName.messages] {
            try? FileManager.default.removeItem(at: path(directory, id, feature))
        }
    }

    public func load<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public func save<T: Encodable>(_ value: T) {
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            // Keep the in-memory copy. File errors may include private paths.
        }
    }

    public func stop() {
        pending.removeAll()
        banner?(nil)
        banner = nil
        send = nil
        timeout = nil
    }

    public func cancel(_ kind: String) {
        pending = pending.filter { $0.value.kind != kind }
    }

    public func kind(_ id: String) -> String? { pending[id]?.kind }

    @discardableResult
    public func finish(_ id: String) -> String? { pending.removeValue(forKey: id)?.kind }

    /// Adds a pending request before sending, so a reply that arrives at once finds it.
    @discardableResult
    public func request<T: Encodable>(_ payload: T, id: String, kind: String) -> Bool {
        guard let json = FeatureWire.encode(payload) else { return false }
        pending[id] = (kind, Date().addingTimeInterval(Self.requestTimeout))
        guard send?(json) == true else {
            pending.removeValue(forKey: id)
            return false
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.requestTimeout))
            guard !Task.isCancelled else { return }
            self?.expire()
        }
        return true
    }

    /// Sends a message whose result the phone does not report (legacy `dial` and `compose`).
    @discardableResult
    public func sendNow<T: Encodable>(_ payload: T) -> Bool {
        guard let json = FeatureWire.encode(payload) else { return false }
        return send?(json) == true
    }

    public func expire(now: Date = Date()) {
        let expired = pending.filter { $0.value.deadline <= now }.map { ($0.key, $0.value.kind) }
        for (id, kind) in expired {
            pending.removeValue(forKey: id)
            timeout?(id, kind)
        }
    }
}

public struct PhoneReply: Decodable {
    public let ok: Bool?
    public let error: String?
    public let reason: String?
    public let scope: String?
    public let messageId: String?
    public let state: String?
    public let threadId: String?
    public let cursor: String?
    public let reset: Bool?

    public var failure: String {
        switch reason ?? error {
        case "disabled":
            return String(localized: "Turn on sharing for this feature on your phone.")
        case "permission":
            return String(localized: "Grant the required permission to Nexus on your phone.")
        case "unavailable":
            return String(localized: "This action is unavailable on the phone.")
        case "failed":
            return String(localized: "The phone could not complete the request.")
        case "timeout":
            return String(localized: "The phone did not respond.")
        case .some(let text) where !text.isEmpty:
            return String(localized: String.LocalizationValue(text))
        default:
            return String(localized: "The phone could not complete the request.")
        }
    }
}

public enum PhoneDirection: String, Codable {
    case incoming, outgoing
}

public struct PhonePage<Item: Decodable>: Decodable {
    public let items: [Item]
    public let cursor: String?
    public let threadId: String?
    public let reset: Bool?
}

/// Limits and checks shared by the phone schemas in nexus-core/docs/protocol.md.
public enum PhoneRules {
    public static let maxPage = 200
    /// The largest identifier in a feature message, in UTF-8 bytes.
    public static let maxID = 128

    public static func identifier(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= maxID
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    public static func short(_ text: String, _ maxBytes: Int) -> Bool {
        text.utf8.count <= maxBytes
    }

    public static func timestamp(_ milliseconds: Int64) -> Bool {
        milliseconds >= 0 && milliseconds <= 253_402_300_799_999
    }

    /// Digits with the characters a written phone number may have. An empty caller is checked separately.
    public static func phoneNumber(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 64 else { return false }
        var digits = 0
        for character in text {
            guard character.isASCII else { return false }
            if character >= "0" && character <= "9" {
                digits += 1
            } else if !" +-().*#,;".contains(character) {
                return false
            }
        }
        return digits > 0
    }
}

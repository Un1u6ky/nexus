import Foundation

/// What this Mac lets one confirmed device do, set on the device's page. Everything is on until turned off,
/// so only the turned-off devices are kept. This Mac checks it on its own side: a device that is off gets
/// no clipboard from here, and its clipboard, remote commands, and notifications are dropped here.
public struct DevicePermissions: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case clipboard
        case remote
        case notifications
        /// A computer's links open in the browser here; off, they go to the clipboard.
        case links
        /// The shared pointer goes to the computer and comes from it.
        case pointer
    }

    private var off: [Kind: Set<UUID>]

    public init(off: [Kind: Set<UUID>] = [:]) {
        self.off = off
    }

    public func allows(_ kind: Kind, _ id: UUID) -> Bool {
        !(off[kind]?.contains(id) ?? false)
    }

    public mutating func set(_ kind: Kind, _ id: UUID, allowed: Bool) {
        var ids = off[kind] ?? []
        if allowed { ids.remove(id) } else { ids.insert(id) }
        off[kind] = ids
    }

    /// A removed device starts again with everything on when it is added back.
    public mutating func forget(_ id: UUID) {
        for kind in Kind.allCases { off[kind]?.remove(id) }
    }

    public var stored: [String: [String]] {
        Dictionary(uniqueKeysWithValues: off.map { ($0.key.rawValue, $0.value.map(\.uuidString).sorted()) })
    }

    public init(stored: [String: [String]]) {
        var off: [Kind: Set<UUID>] = [:]
        for (key, ids) in stored {
            guard let kind = Kind(rawValue: key) else { continue }
            off[kind] = Set(ids.compactMap(UUID.init(uuidString:)))
        }
        self.off = off
    }
}

/// Thread-safe copy of the clipboard switch and device permissions for callbacks from the core's web threads.
public final class WebAccessPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var clipboardEnabled = true
    private var permissions = DevicePermissions()

    public init() {}

    public func update(clipboardEnabled: Bool, permissions: DevicePermissions) {
        lock.lock()
        self.clipboardEnabled = clipboardEnabled
        self.permissions = permissions
        lock.unlock()
    }

    public func allowsClipboard(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return clipboardEnabled && permissions.allows(.clipboard, id)
    }

    public func allowsNotifications(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return permissions.allows(.notifications, id)
    }
}

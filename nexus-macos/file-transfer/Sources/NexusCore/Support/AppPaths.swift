import Foundation

public struct AppPaths: Sendable, Equatable {
    public var root: URL

    public var identityFile: URL { root.appendingPathComponent("identity.json") }
    public var trustFile: URL { root.appendingPathComponent("trust.json") }

    public init(root: URL) {
        self.root = root
    }

    public static func production() -> AppPaths {
        if let override = ProcessInfo.processInfo.environment["NEXUS_HOME"], !override.isEmpty {
            return AppPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return AppPaths(root: base.appendingPathComponent("Nexus", isDirectory: true))
    }

    public func ensure() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
}

public enum KeyTag {
    public static let production = "local.nexus.identity.v1"

    public static func current(explicit: String? = nil) -> String {
        if let explicit, !explicit.isEmpty { return explicit }
        if let env = ProcessInfo.processInfo.environment["NEXUS_KEY_TAG"], !env.isEmpty {
            return env
        }
        return production
    }
}

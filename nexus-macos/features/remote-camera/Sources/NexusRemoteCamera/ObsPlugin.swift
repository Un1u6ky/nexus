import Foundation

/// The Nexus Camera source for OBS. The app carries a built copy in its bundle
/// (`Contents/Resources/nexus-camera.plugin`) and copies it into the user's OBS plug-in folder.
/// No password is needed: the folder belongs to this user.
public enum ObsPlugin {
    public enum Status: Equatable {
        /// This build of Nexus has no plug-in inside (it was packaged without the OBS headers).
        case notBundled
        case notInstalled
        /// A plug-in is installed but differs from the one in this build.
        case outdated
        case installed
    }

    public static let bundleName = "nexus-camera.plugin"

    public static var bundled: URL? {
        Bundle.main.url(forResource: "nexus-camera", withExtension: "plugin")
    }

    public static var destination: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obs-studio/plugins", isDirectory: true)
            .appendingPathComponent(bundleName, isDirectory: true)
    }

    /// OBS in /Applications or in ~/Applications.
    public static var obsInstalled: Bool {
        let names = ["/Applications/OBS.app", NSHomeDirectory() + "/Applications/OBS.app"]
        return names.contains { FileManager.default.fileExists(atPath: $0) }
    }

    public static func currentStatus() -> Status {
        guard let bundled else { return .notBundled }
        guard let installed = binary(destination) else { return .notInstalled }
        if let bundledHash = sourceHash(bundled), !bundledHash.isEmpty {
            return sourceHash(destination) == bundledHash ? .installed : .outdated
        }
        return status(bundled: binary(bundled), installed: installed)
    }

    private static func sourceHash(_ plugin: URL) -> String? {
        guard let text = try? String(contentsOf: plugin.appendingPathComponent("Contents/Resources/source-hash"), encoding: .utf8) else {
            return nil
        }
        let hash = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash.isEmpty ? nil : hash
    }

    /// The plug-in binary compared byte for byte: the same bytes mean the same build and signature.
    public static func status(bundled: Data?, installed: Data?) -> Status {
        guard let bundled else { return .notBundled }
        guard let installed else { return .notInstalled }
        return installed == bundled ? .installed : .outdated
    }

    /// Copies the bundled plug-in over any older one. OBS reads it the next time it opens.
    public static func install() throws {
        guard let source = bundled else { throw CocoaError(.fileNoSuchFile) }
        let manager = FileManager.default
        let target = destination
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Remove first: copying over a bundle in place keeps stale files and can break its signature.
        if manager.fileExists(atPath: target.path) {
            try manager.removeItem(at: target)
        }
        try manager.copyItem(at: source, to: target)
    }

    private static func binary(_ plugin: URL) -> Data? {
        try? Data(contentsOf: plugin.appendingPathComponent("Contents/MacOS/nexus-camera"))
    }
}

import Foundation

/// Nexus Microphone, the HAL driver that lists the phone as an input for other apps. The signed driver ships inside
/// Nexus.app (Contents/Resources/NexusMicrophone.driver). The Remote audio page copies it into
/// /Library/Audio/Plug-Ins/HAL after one administrator prompt, and again when the driver changes.
public enum MicrophoneDriver {
    public enum Status: Equatable {
        /// This build carries no driver (swift run). The page shows nothing.
        case notBundled
        case missing
        case outdated
        case current
    }

    public static let installedPath = "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"

    public static var bundledPath: String? {
        Bundle.main.resourceURL?.appendingPathComponent("NexusMicrophone.driver").path
    }

    /// The bundled driver also lists equivalent hashes used by older releases.
    public static func status(bundled: String?, installed: String?, compatible: [String] = []) -> Status {
        guard let bundled, !bundled.isEmpty else { return .notBundled }
        guard let installed, !installed.isEmpty else { return .missing }
        return bundled == installed || compatible.contains(installed) ? .current : .outdated
    }

    public static func currentStatus() -> Status {
        let bundled = bundledPath
        let compatible = bundled.flatMap {
            try? String(contentsOfFile: $0 + "/Contents/Resources/compatible-source-hashes", encoding: .utf8)
        }?.split(whereSeparator: \.isNewline).map(String.init) ?? []
        return status(bundled: bundled.flatMap(hash(in:)), installed: hash(in: installedPath), compatible: compatible)
    }

    static func hash(in driver: String) -> String? {
        guard FileManager.default.isExecutableFile(atPath: driver + "/Contents/MacOS/NexusMicrophone") else { return nil }
        return (try? String(contentsOfFile: driver + "/Contents/Resources/source-hash", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The administrator command. The two shared files belong to this user, who writes them, and to coreaudiod's group,
    /// which reads them; no other user of this Mac can read or write the phone's microphone. rm before cp: copying over the loaded binary keeps its inode, and coreaudiod then
    /// kills the driver's helper for an invalid signature. coreaudiod restarts to load the new driver.
    public static let installScript = """
    on run argv
        set source to item 1 of argv
        set target to item 2 of argv
        set share to target & "/Contents/Resources/"
        set files to quoted form of (share & "nexus-microphone") & " " & quoted form of (share & "nexus-microphone-live")
        do shell script "mkdir -p /Library/Audio/Plug-Ins/HAL && rm -rf " & quoted form of target & " && cp -R " & quoted form of source & " " & quoted form of target & " && chown " & quoted form of ((item 4 of argv) & ":_coreaudiod") & " " & files & " && chmod 640 " & files & " && (killall coreaudiod || true)" with prompt (item 3 of argv) with administrator privileges
    end run
    """

    /// Installs the driver from this app. Blocks until it is done; call it off the main thread.
    /// Returns nil on success, otherwise what went wrong.
    public static func install() -> InstallError? {
        guard let source = bundledPath, hash(in: source) != nil else { return .notBundled }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let prompt = String(localized: "Nexus wants to install Nexus Microphone, so other apps can use the phone microphone.")
        process.arguments = ["-e", installScript, source, installedPath, prompt, NSUserName()]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failed
        }
        let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            // -128 is "User canceled."
            return output.contains("-128") ? .cancelled : .failed
        }

        // launchd starts coreaudiod again. Wait for it before anything opens an audio device.
        for _ in 0..<20 {
            if coreaudiodRunning() { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return currentStatus() == .current ? nil : .failed
    }

    public enum InstallError: Error, Equatable {
        case notBundled
        case cancelled
        case failed
    }

    private static func coreaudiodRunning() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "coreaudiod"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

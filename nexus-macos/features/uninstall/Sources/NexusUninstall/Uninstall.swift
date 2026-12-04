import Foundation
import ServiceManagement

/// Settings › Uninstall Nexus. The one list of what Nexus leaves on this Mac: the button, and the microphone
/// removal that runs after the app is deleted by hand (MicrophoneDriverCleanup), both use it.
public enum Uninstall {
    /// This bundle's id: a test copy with its own id leaves the real Nexus's preferences, permissions, and tasks alone.
    public static let bundleID = Bundle.main.bundleIdentifier ?? "local.nexus.macos"
    /// build-pkg.sh names the receipt after the bundle id.
    public static let packageID = bundleID + ".pkg"
    public static let microphoneCleanupLabel = bundleID + ".remove-microphone"

    /// A file or folder. `~/` paths are in the home folder.
    public struct Location: Hashable, Sendable {
        public let path: String

        public init(_ path: String) {
            self.path = path
        }

        public var inHome: Bool { path.hasPrefix("~/") }

        public func url(home: URL) -> URL {
            inHome ? home.appendingPathComponent(String(path.dropFirst(2))) : URL(fileURLWithPath: path)
        }

        /// For a bash script: `"$HOME"/'Library/…'` or `'/Library/…'`.
        public var shell: String {
            inHome ? "\"$HOME\"/" + Uninstall.quote(String(path.dropFirst(2))) : Uninstall.quote(path)
        }
    }

    public static let systemMicrophone = Location("/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver")
    /// Builds before 1.0 put the driver into the home folder.
    public static let userMicrophone = Location("~/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver")
    public static let microphoneCleanupAgent = Location("~/Library/LaunchAgents/\(microphoneCleanupLabel).plist")
    public static let data = Location("~/Library/Application Support/Nexus")
    public static let microphoneCleanupScript = Location("~/Library/Application Support/Nexus/remove-microphone.sh")
    public static let obsPlugin = Location("~/Library/Application Support/obs-studio/plugins/nexus-camera.plugin")
    /// macOS writes these for the app itself; they go after Nexus has quit, or it would write them again.
    public static let afterExit: [Location] = [
        Location("~/Library/Preferences/\(bundleID).plist"),
        Location("~/Library/Caches/\(bundleID)"),
        Location("~/Library/HTTPStorages/\(bundleID)"),
        Location("~/Library/Saved Application State/\(bundleID).savedState"),
    ]
    /// The device key and the trust list inside `data`, kept when the person keeps them.
    public static let identityFiles = ["identity.json", "trust.json"]

    public enum Kind: String, CaseIterable, Sendable {
        case microphone
        case microphoneCleanup
        case loginItem
        case obsPlugin
        case identity
        case data
        case preferences
        case receipt
        case app
    }

    public struct Item: Hashable, Sendable {
        public let kind: Kind
        public let locations: [Location]
        public let needsAdministrator: Bool

        /// What the confirmation lists, in English; the window translates it.
        public var title: String {
            switch kind {
            case .microphone: "Nexus Microphone, the phone microphone for other apps"
            case .microphoneCleanup: "The task that removes Nexus Microphone after Nexus is deleted"
            case .loginItem: "Launch at login"
            case .obsPlugin: "The OBS plug-in"
            case .identity: "The device key and the list of trusted devices"
            case .data: "Settings, clipboard history, and device details"
            case .preferences: "Preferences and caches"
            case .receipt: "The installer receipt"
            case .app: "Nexus.app (moved to the Trash)"
            }
        }
    }

    /// Everything Nexus can leave on a Mac, in the order it is removed.
    public static func everything(app: URL) -> [Item] {
        [
            Item(kind: .microphone, locations: [systemMicrophone, userMicrophone], needsAdministrator: true),
            Item(kind: .microphoneCleanup, locations: [microphoneCleanupAgent, microphoneCleanupScript], needsAdministrator: false),
            Item(kind: .loginItem, locations: [], needsAdministrator: false),
            Item(kind: .obsPlugin, locations: [obsPlugin], needsAdministrator: false),
            Item(kind: .identity, locations: identityFiles.map { Location("~/Library/Application Support/Nexus/\($0)") }, needsAdministrator: false),
            Item(kind: .data, locations: [data], needsAdministrator: false),
            Item(kind: .preferences, locations: afterExit, needsAdministrator: false),
            Item(kind: .receipt, locations: [], needsAdministrator: true),
            Item(kind: .app, locations: [Location(app.path)], needsAdministrator: false),
        ]
    }

    /// What this Mac actually has.
    public struct Probe {
        public var home: URL
        public var app: URL
        public var exists: (URL) -> Bool
        public var loginItemOn: Bool
        public var receipt: Bool

        public init(home: URL, app: URL, exists: @escaping (URL) -> Bool, loginItemOn: Bool, receipt: Bool) {
            self.home = home
            self.app = app
            self.exists = exists
            self.loginItemOn = loginItemOn
            self.receipt = receipt
        }

        public static func current() -> Probe {
            Probe(
                home: FileManager.default.homeDirectoryForCurrentUser,
                app: Bundle.main.bundleURL,
                exists: { FileManager.default.fileExists(atPath: $0.path) },
                loginItemOn: [.enabled, .requiresApproval].contains(SMAppService.mainApp.status),
                receipt: Uninstall.run("/usr/sbin/pkgutil", ["--pkg-info", packageID]) == 0
            )
        }
    }

    /// The items this Mac has. Without `forgetIdentity` the key and the trust list stay and are not listed.
    public static func present(_ probe: Probe, forgetIdentity: Bool) -> [Item] {
        everything(app: probe.app).filter { item in
            switch item.kind {
            case .loginItem: return probe.loginItemOn
            case .receipt: return probe.receipt
            case .identity: return forgetIdentity && item.locations.contains { probe.exists($0.url(home: probe.home)) }
            case .data:
                // The cleanup script has its own row, and a kept key and trust list are not removed.
                let folder = data.url(home: probe.home)
                let skip = ["remove-microphone.sh"] + (forgetIdentity ? [] : identityFiles)
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                return probe.exists(folder) && (names.isEmpty || names.contains { !skip.contains($0) })
            default: return item.locations.contains { probe.exists($0.url(home: probe.home)) }
            }
        }
    }

    // MARK: - Administrator

    /// One shell command run as root, or nil when nothing needs an administrator. `appWritable` false: the
    /// installer package put Nexus.app in /Applications as root's, so this user gets it back to move it to the Trash.
    public static func administratorCommand(items: [Item], home: URL, user: String, app: URL, appWritable: Bool) -> String? {
        var parts: [String] = []
        if items.contains(where: { $0.kind == .microphone }) {
            parts.append("rm -rf \(quote(systemMicrophone.path)) \(quote(userMicrophone.url(home: home).path))")
            parts.append("(killall coreaudiod || true)")
        }
        if items.contains(where: { $0.kind == .receipt }) {
            parts.append("(pkgutil --forget \(quote(packageID)) >/dev/null || true)")
        }
        if items.contains(where: { $0.kind == .app }), !appWritable {
            parts.append("chown -R \(quote(user)) \(quote(app.path))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    static let administratorScript = """
    on run argv
        do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges
    end run
    """

    public enum AdministratorResult: Equatable, Sendable {
        case done
        case cancelled
        case failed
    }

    /// Asks for the administrator password once. Blocks; call it off the main thread.
    public static func runAsAdministrator(_ command: String, prompt: String) -> AdministratorResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", administratorScript, command, prompt]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return .failed }
        let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if process.terminationStatus == 0 { return .done }
        // -128 is "User canceled."
        return output.contains("-128") ? .cancelled : .failed
    }

    // MARK: - This user's part

    /// Removes this user's part of `items`. `keepMicrophoneCleanup`: the driver stayed (the password was refused),
    /// so the task that removes it once Nexus.app is gone stays too. Returns the items that could not be removed.
    @discardableResult
    public static func removeUserItems(_ items: [Item], home: URL, keepMicrophoneCleanup: Bool, loginItem: () throws -> Void = unregisterLoginItem) -> [Item] {
        let manager = FileManager.default
        var failed: [Item] = []
        for item in items where !item.needsAdministrator {
            var ok = true
            switch item.kind {
            case .microphoneCleanup:
                if keepMicrophoneCleanup { continue }
                run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(microphoneCleanupLabel)"])
                for location in item.locations {
                    ok = remove(location.url(home: home), manager) && ok
                }
            case .loginItem:
                ok = (try? loginItem()) != nil
            case .obsPlugin:
                ok = remove(obsPlugin.url(home: home), manager)
            case .data:
                var keep = keepMicrophoneCleanup ? ["remove-microphone.sh"] : []
                if !items.contains(where: { $0.kind == .identity }) {
                    keep += identityFiles
                }
                ok = emptyFolder(data.url(home: home), keeping: Set(keep), manager)
            case .identity, .preferences, .app, .microphone, .receipt:
                // The core forgets the key; preferences go after exit; the app goes last.
                continue
            }
            if !ok { failed.append(item) }
        }
        return failed
    }

    /// Turns launch at login off. An error from an item that is already off is not a failure.
    public static func unregisterLoginItem() throws {
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            if [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) { throw error }
        }
    }

    /// Removes what is inside `folder` except `keeping`, then the folder itself when nothing is left.
    static func emptyFolder(_ folder: URL, keeping: Set<String>, _ manager: FileManager) -> Bool {
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return true }
        var ok = true
        for name in names where !keeping.contains(name) {
            ok = remove(folder.appendingPathComponent(name), manager) && ok
        }
        if (try? manager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? manager.removeItem(at: folder)
        }
        return ok
    }

    static func remove(_ url: URL, _ manager: FileManager) -> Bool {
        guard manager.fileExists(atPath: url.path) else { return true }
        return (try? manager.removeItem(at: url)) != nil
    }

    // MARK: - After Nexus quits

    /// Waits for Nexus to quit, then removes its preferences and caches and resets its privacy permissions.
    public static func afterExitScript(pid: Int32) -> String {
        var lines = [
            "#!/bin/bash",
            "while kill -0 \(pid) 2>/dev/null; do sleep 0.5; done",
            "defaults delete \(quote(bundleID)) >/dev/null 2>&1 || true",
        ]
        lines += afterExit.map { "rm -rf \($0.shell)" }
        lines.append("tccutil reset All \(quote(bundleID)) >/dev/null 2>&1 || true")
        lines.append("rm -f \"$0\"")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Starts the after-exit script on its own; it outlives Nexus.
    public static func startAfterExit() {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-uninstall-\(UUID().uuidString).sh")
        do {
            try afterExitScript(pid: getpid()).write(to: script, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            NSLog("Nexus could not start the cleanup after quitting: \(error.localizedDescription)")
        }
    }

    /// Unregisters the Finder extension and moves Nexus.app to the Trash. A running app can be moved; it quits next.
    public static func trashApp(_ app: URL) -> Bool {
        let finderSync = app.appendingPathComponent("Contents/PlugIns/NexusFinderSync.appex")
        if FileManager.default.fileExists(atPath: finderSync.path) {
            run("/usr/bin/pluginkit", ["-r", finderSync.path])
        }
        return (try? FileManager.default.trashItem(at: app, resultingItemURL: nil)) != nil
    }

    // MARK: - The whole button

    public struct Options: Sendable {
        public var forgetIdentity: Bool
        public var administratorPrompt: String

        public init(forgetIdentity: Bool, administratorPrompt: String) {
            self.forgetIdentity = forgetIdentity
            self.administratorPrompt = administratorPrompt
        }
    }

    public struct Outcome: Sendable {
        /// What stays on this Mac.
        public var left: [Item] = []
        /// The administrator step was refused or failed.
        public var administratorRefused = false
        /// Nexus.app is in the Trash and Nexus quits now.
        public var appRemoved = false
        public var identityError: String?
    }

    /// Runs the steps in order: administrator part, the key, this user's part, the app. `stop` has already stopped
    /// sharing, the camera, the microphone, the virtual display, and closed the core. `forget` removes the device key
    /// through the core. Blocks; call it off the main thread. Quitting is the caller's.
    public static func perform(_ options: Options, probe: Probe, forget: () -> String?) -> Outcome {
        let items = present(probe, forgetIdentity: options.forgetIdentity)
        var outcome = Outcome()
        let admin = items.filter(\.needsAdministrator)
        let appWritable = FileManager.default.isWritableFile(atPath: probe.app.path)
        if let command = administratorCommand(items: items, home: probe.home, user: NSUserName(), app: probe.app, appWritable: appWritable) {
            if runAsAdministrator(command, prompt: options.administratorPrompt) != .done {
                outcome.administratorRefused = true
                outcome.left += admin
            }
        }
        let microphoneStays = outcome.administratorRefused && items.contains { $0.kind == .microphone }
        if options.forgetIdentity, items.contains(where: { $0.kind == .identity }) {
            if let error = forget() {
                outcome.identityError = error
                outcome.left += items.filter { $0.kind == .identity }
            }
        }
        outcome.left += removeUserItems(items, home: probe.home, keepMicrophoneCleanup: microphoneStays)
        if microphoneStays, let cleanup = items.first(where: { $0.kind == .microphoneCleanup }) {
            outcome.left.append(cleanup)
        }
        // Only an app the person can move goes; a refused chown leaves it where it is.
        if FileManager.default.isWritableFile(atPath: probe.app.path) {
            startAfterExit()
            outcome.appRemoved = trashApp(probe.app)
        }
        if !outcome.appRemoved, let app = items.first(where: { $0.kind == .app }) {
            outcome.left.append(app)
        }
        return outcome
    }

    // MARK: - Helpers

    /// Single quotes for the shell.
    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Not waitUntilExit: it turns the run loop, and on the main thread that redraws SwiftUI in the middle of an update.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return -1 }
        exited.wait()
        return process.terminationStatus
    }
}

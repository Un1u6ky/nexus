import Foundation
import NexusRemoteAudio
import NexusUninstall

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let manager = FileManager.default
let home = manager.temporaryDirectory.appendingPathComponent("nexus-uninstall-\(UUID().uuidString)", isDirectory: true)
let app = home.appendingPathComponent("Applications/Nexus.app", isDirectory: true)
defer { try? manager.removeItem(at: home) }

func touch(_ location: Uninstall.Location, _ name: String? = nil) {
    var url = location.url(home: home)
    if let name {
        url = url.appendingPathComponent(name)
    }
    try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    manager.createFile(atPath: url.path, contents: Data("x".utf8))
}

func probe(loginItemOn: Bool = false, receipt: Bool = false) -> Uninstall.Probe {
    // Only the temporary home: this Mac's own /Library may hold a real Nexus Microphone.
    Uninstall.Probe(home: home, app: app, exists: { $0.path.hasPrefix(home.path) && manager.fileExists(atPath: $0.path) }, loginItemOn: loginItemOn, receipt: receipt)
}

// Every place Nexus writes on a Mac is in the one list.
let listed = Set(Uninstall.everything(app: app).flatMap(\.locations).map(\.path))
for written in [
    "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver",
    "~/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver",
    "~/Library/LaunchAgents/local.nexus.macos.remove-microphone.plist",
    "~/Library/Application Support/Nexus",
    "~/Library/Application Support/Nexus/remove-microphone.sh",
    "~/Library/Application Support/obs-studio/plugins/nexus-camera.plugin",
    "~/Library/Preferences/local.nexus.macos.plist",
    app.path,
] {
    check(listed.contains(written), "\(written) is in the uninstall list")
}
check(Uninstall.everything(app: app).first { $0.kind == .microphone }?.needsAdministrator == true, "the microphone needs an administrator")

// The microphone removal after a manual delete uses the same paths.
let script = MicrophoneDriverCleanup.removalScript
check(script.contains(Uninstall.userMicrophone.shell), "the removal script deletes the old per-user driver")
check(script.contains(Uninstall.systemMicrophone.path), "the removal script deletes the system driver")
check(script.contains(Uninstall.microphoneCleanupAgent.shell), "the removal script removes its own launch agent")
check(script.contains("if [ -d \"$app\" ]"), "removal leaves the driver while the app is still installed")

// Only what is there is listed.
check(Uninstall.present(probe(), forgetIdentity: true).isEmpty, "an empty home lists nothing")
touch(Uninstall.obsPlugin, "Contents/Info.plist")
touch(Uninstall.data, "identity.json")
touch(Uninstall.data, "trust.json")
touch(Uninstall.data, "clipboard-history.json")
touch(Uninstall.microphoneCleanupAgent)
try? manager.createDirectory(at: app, withIntermediateDirectories: true)
var kinds = Set(Uninstall.present(probe(loginItemOn: true, receipt: true), forgetIdentity: true).map(\.kind))
check(kinds == [.obsPlugin, .identity, .data, .microphoneCleanup, .loginItem, .receipt, .app], "the present items are listed: \(kinds)")
kinds = Set(Uninstall.present(probe(), forgetIdentity: false).map(\.kind))
check(!kinds.contains(.identity), "a kept key is not listed")

// The administrator command: one prompt, quoted paths.
let items = Uninstall.everything(app: app)
let command = Uninstall.administratorCommand(items: items, home: home, user: "o'neil", app: app, appWritable: false) ?? ""
check(command.contains("rm -rf '/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver'"), "root removes the system driver")
check(command.contains("killall coreaudiod"), "coreaudiod restarts once the driver is gone")
check(command.contains("pkgutil --forget 'local.nexus.macos.pkg'"), "the receipt is forgotten")
check(command.contains("chown -R 'o'\\''neil'"), "a root-owned app is given back to the user, quoted")
check(Uninstall.administratorCommand(items: items.filter { !$0.needsAdministrator }, home: home, user: "me", app: app, appWritable: true) == nil,
      "nothing for an administrator asks for no password")

// This user's part in a temporary home: the key stays when the person keeps it.
var unregistered = false
var failed = Uninstall.removeUserItems(Uninstall.present(probe(loginItemOn: true), forgetIdentity: false), home: home, keepMicrophoneCleanup: false) { unregistered = true }
check(failed.isEmpty, "this user's part is removed: \(failed.map(\.kind))")
check(unregistered, "launch at login is turned off")
check(!manager.fileExists(atPath: Uninstall.obsPlugin.url(home: home).path), "the OBS plug-in is gone")
check(!manager.fileExists(atPath: Uninstall.microphoneCleanupAgent.url(home: home).path), "the cleanup agent is gone")
let data = Uninstall.data.url(home: home)
check(!manager.fileExists(atPath: data.appendingPathComponent("clipboard-history.json").path), "the clipboard history is gone")
check(manager.fileExists(atPath: data.appendingPathComponent("identity.json").path), "a kept device key stays")
check(manager.fileExists(atPath: data.appendingPathComponent("trust.json").path), "a kept trust list stays")
check(manager.fileExists(atPath: app.path), "the app is not touched by this user's part")

// Forgetting the key empties the folder and removes it. A refused password keeps the microphone cleanup.
touch(Uninstall.microphoneCleanupScript)
touch(Uninstall.microphoneCleanupAgent)
failed = Uninstall.removeUserItems(Uninstall.present(probe(), forgetIdentity: true), home: home, keepMicrophoneCleanup: true) {}
check(failed.isEmpty, "the second pass removes everything it can")
check(manager.fileExists(atPath: Uninstall.microphoneCleanupScript.url(home: home).path), "the cleanup script stays while the driver stays")
check(manager.fileExists(atPath: Uninstall.microphoneCleanupAgent.url(home: home).path), "the cleanup agent stays while the driver stays")
check(!manager.fileExists(atPath: data.appendingPathComponent("identity.json").path), "a forgotten key's file is gone")
try? manager.removeItem(at: Uninstall.microphoneCleanupScript.url(home: home))
_ = Uninstall.removeUserItems(Uninstall.present(probe(), forgetIdentity: true), home: home, keepMicrophoneCleanup: false) {}
check(!manager.fileExists(atPath: data.path), "an empty data folder is removed")

// After exit: waits for this process, then removes preferences and resets permissions.
let after = Uninstall.afterExitScript(pid: 4242)
check(after.contains("kill -0 4242"), "the script waits for Nexus to quit")
check(after.contains("defaults delete 'local.nexus.macos'"), "the preferences domain is deleted")
check(after.contains("tccutil reset All 'local.nexus.macos'"), "privacy permissions are reset")
check(Uninstall.quote("a'b") == "'a'\\''b'", "single quotes are escaped for the shell")

print("uninstall tests passed")

import Foundation

/// Removes Nexus Microphone after the app bundle is gone. macOS does not notify an app when it is deleted.
public enum MicrophoneDriverCleanup {
    private static let label = "local.nexus.macos.remove-microphone"

    public static func install() {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support/Nexus", isDirectory: true)
        let script = support.appendingPathComponent("remove-microphone.sh")
        let plist = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
        do {
            try fileManager.createDirectory(at: support, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            try removalScript.write(to: script, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let job: [String: Any] = [
                "Label": label,
                "ProgramArguments": ["/bin/bash", script.path, Bundle.main.bundlePath],
                "WatchPaths": [Bundle.main.bundlePath],
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            try data.write(to: plist, options: .atomic)
            reload(plist)
        } catch {
            NSLog("Nexus could not install microphone removal: \(error.localizedDescription)")
        }
    }

    private static func reload(_ plist: URL) {
        let domain = "gui/\(getuid())"
        let bootout = Process()
        bootout.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        bootout.arguments = ["bootout", "\(domain)/\(label)"]
        try? bootout.run()
        bootout.waitUntilExit()
        let bootstrap = Process()
        bootstrap.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        bootstrap.arguments = ["bootstrap", domain, plist.path]
        try? bootstrap.run()
        bootstrap.waitUntilExit()
        if bootstrap.terminationStatus != 0 {
            NSLog("Nexus could not start microphone removal (\(bootstrap.terminationStatus)).")
        }
    }

    public static let removalScript = """
    #!/bin/bash
    set -u
    app="${1:-}"
    if [ -z "$app" ] || [ -d "$app" ]; then
        exit 0
    fi
    sleep 45
    if [ -d "$app" ]; then
        exit 0
    fi
    rm -rf "$HOME/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"
    system_driver="/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver"
    if [ -d "$system_driver" ]; then
        command='rm -rf /Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver; killall coreaudiod || true'
    else
        command='killall coreaudiod || true'
    fi
    if ! osascript -e "do shell script \\"$command\\" with administrator privileges"; then
        exit 0
    fi
    launchctl bootout "gui/$(id -u)/local.nexus.macos.remove-microphone" >/dev/null 2>&1 || true
    rm -f "$HOME/Library/LaunchAgents/local.nexus.macos.remove-microphone.plist"
    rm -f "$HOME/Library/Application Support/Nexus/remove-microphone.sh"
    rmdir "$HOME/Library/Application Support/Nexus" >/dev/null 2>&1 || true
    """
}

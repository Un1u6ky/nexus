import Foundation

/// Names are stable so the phone can also run the commands once Shortcuts synchronizes them.
enum FocusShortcut: String, CaseIterable {
    case on = "Nexus Focus On"
    case off = "Nexus Focus Off"
    case status = "Nexus Focus Status"

    func workflow() throws -> Data {
        let actions: [[String: Any]]
        switch self {
        case .on:
            actions = [Self.action("dnd.set", ["Enabled": 1, "AssertionType": "Turned Off"])]
        case .off:
            actions = [Self.action("dnd.set", ["Enabled": 0])]
        case .status:
            // Get Current Focus → If it has any value → Text on; Otherwise → Text off.
            // The End If action returns the result from the selected branch.
            let focus = UUID().uuidString
            let group = UUID().uuidString
            let output: [String: Any] = [
                "WFSerializationType": "WFTextTokenAttachment",
                "Value": ["Type": "ActionOutput", "OutputUUID": focus, "OutputName": "Current Focus"],
            ]
            actions = [
                Self.action("dnd.getfocus", ["UUID": focus]),
                Self.action("conditional", [
                    "GroupingIdentifier": group, "WFControlFlowMode": 0, "WFCondition": 100,
                    "WFInput": ["Type": "Variable", "Variable": output],
                ]),
                Self.action("gettext", ["WFTextActionText": "on"]),
                Self.action("conditional", ["GroupingIdentifier": group, "WFControlFlowMode": 1]),
                Self.action("gettext", ["WFTextActionText": "off"]),
                Self.action("conditional", ["GroupingIdentifier": group, "WFControlFlowMode": 2]),
            ]
        }

        // Shortcuts accepts a binary workflow plist for signing. Omitting FocusModes in dnd.set
        // selects the default Do Not Disturb mode without accessing the user's Focus database.
        let plist: [String: Any] = [
            "WFWorkflowActions": actions,
            "WFWorkflowIcon": ["WFWorkflowIconGlyphNumber": 59511, "WFWorkflowIconStartColor": 4292093695],
            "WFWorkflowClientVersion": "2607.0.6.6",
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowTypes": [String](),
            "WFQuickActionSurfaces": [String](),
            "WFWorkflowInputContentItemClasses": [String](),
            "WFWorkflowImportQuestions": [String](),
            "WFWorkflowHasShortcutInputVariables": false,
            "WFWorkflowHasOutputFallback": false,
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    private static func action(_ identifier: String, _ parameters: [String: Any]) -> [String: Any] {
        ["WFWorkflowActionIdentifier": "is.workflow.actions.\(identifier)", "WFWorkflowActionParameters": parameters]
    }
}

enum ShortcutsTool {
    static func available() async -> Set<String>? {
        guard let result = await invoke(["list"]) else { return nil }
        return Set(result.split(whereSeparator: \.isNewline).map(String.init))
    }

    static func prepare(_ shortcut: FocusShortcut, directory: URL) async -> URL? {
        let unsigned = directory.appendingPathComponent("\(shortcut.rawValue).unsigned.shortcut")
        let signed = directory.appendingPathComponent("\(shortcut.rawValue).shortcut")
        do { try shortcut.workflow().write(to: unsigned, options: .atomic) } catch { return nil }
        guard await invoke(["sign", "--mode", "anyone", "--input", unsigned.path, "--output", signed.path], timeout: 60) != nil,
              FileManager.default.fileExists(atPath: signed.path) else { return nil }
        return signed
    }

    static func run(_ shortcut: FocusShortcut) async -> Bool {
        await invoke(["run", shortcut.rawValue]) != nil
    }

    static func readStatus() async -> Bool? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("focus.txt")
        guard let stdout = await invoke(["run", FocusShortcut.status.rawValue, "--output-path", file.path, "--output-type", "public.plain-text"]) else { return nil }
        let result = (try? String(contentsOf: file, encoding: .utf8)) ?? stdout
        switch result.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }

    /// The command returns before the Focus change necessarily reaches Get Current Focus.
    static func confirmedStatus(
        expected: Bool,
        read: () async -> Bool? = { await readStatus() },
        pause: () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) }
    ) async -> Bool? {
        var actual: Bool?
        for _ in 0..<3 {
            await pause()
            guard !Task.isCancelled else { return nil }
            actual = await read()
            if actual == expected { return actual }
        }
        return actual
    }

    private static func invoke(_ arguments: [String], timeout: TimeInterval = 15) async -> String? {
        await Task.detached(priority: .utility) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            watchdog.cancel()
            return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
        }.value
    }
}

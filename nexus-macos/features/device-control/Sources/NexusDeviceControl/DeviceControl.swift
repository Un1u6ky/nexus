import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import NexusCore
import SwiftUI

/// The output volume of the default speakers, through Core Audio.
public enum SystemVolume {
    private static func device() -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func volumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func muteAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    /// From 0 to 1, or nil when the speakers have no volume of their own (some HDMI outputs).
    public static var volume: Double? {
        guard let id = device() else { return nil }
        var address = volumeAddress()
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return Double(value)
    }

    @discardableResult
    public static func setVolume(_ level: Double) -> Bool {
        guard let id = device() else { return false }
        var address = volumeAddress()
        var value = Float32(min(1, max(0, level)))
        let ok = AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
        if ok, level > 0, muted == true { setMuted(false) }
        return ok
    }

    public static var muted: Bool? {
        guard let id = device() else { return nil }
        var address = muteAddress()
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    @discardableResult
    public static func setMuted(_ on: Bool) -> Bool {
        guard let id = device() else { return false }
        var address = muteAddress()
        var value = UInt32(on ? 1 : 0)
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}

/// The volume one step up or down, in sixteenths as the volume keys do.
public enum VolumeStep {
    public static func next(_ level: Double, up: Bool) -> Double {
        let steps = (level * 16).rounded()
        return min(16, max(0, steps + (up ? 1 : -1))) / 16
    }
}

/// Runs a command from a trusted phone on this Mac.
public enum MacControl {
    public static var hasAccessibility: Bool { AXIsProcessTrusted() }

    /// Asks macOS for Accessibility. Locking and the media keys post keys, which needs it.
    public static func askAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Runs one action. The answer says what went wrong, or nil.
    public static func run(_ command: ControlCommand) -> String? {
        switch command.action {
        case "lock":
            return lock()
        case "sleep":
            return pmset("sleepnow", failure: String(localized: "macOS did not put this Mac to sleep."))
        case "display-sleep":
            return pmset("displaysleepnow", failure: String(localized: "macOS did not turn off the display."))
        case "shutdown":
            return shutDown()
        case "volume-up", "volume-down":
            let now = SystemVolume.volume ?? 0.5
            return SystemVolume.setVolume(VolumeStep.next(now, up: command.action == "volume-up")) ? nil : String(localized: "These speakers have no volume of their own.")
        case "set-volume":
            guard let value = command.value else { return nil }
            return SystemVolume.setVolume(value) ? nil : String(localized: "These speakers have no volume of their own.")
        case "mute":
            return SystemVolume.setMuted(!(SystemVolume.muted ?? false)) ? nil : String(localized: "These speakers cannot be muted.")
        default:
            return String(localized: "Unknown command.")
        }
    }

    /// Locks the screen the way the Apple menu's Lock Screen does. A typed Control-Command-Q can land in the
    /// front app instead, which only beeps, so the shortcut is the fallback when the system call is missing.
    public static func lock() -> String? {
        typealias LockNow = @convention(c) () -> Int32
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        if let handle = dlopen(path, RTLD_LAZY), let symbol = dlsym(handle, "SACLockScreenImmediate") {
            let lockNow = unsafeBitCast(symbol, to: LockNow.self)
            if lockNow() == 0 { return nil }
        }
        guard hasAccessibility else {
            askAccessibility()
            return String(localized: "Nexus needs Accessibility to lock this Mac.")
        }
        postKey(12, flags: [.maskCommand, .maskControl])
        return nil
    }

    public static func state() -> ControlState {
        ControlState(
            volume: SystemVolume.volume,
            muted: SystemVolume.muted,
            actions: ControlCommand.deviceActions + ControlCommand.mediaActions
        )
    }

    /// Shuts the Mac down as the Apple menu does: apps may still ask to save. macOS asks once whether Nexus
    /// may control System Events.
    public static func shutDown() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "delay 0.5", "-e", "tell application \"System Events\" to shut down"]
        do {
            try process.run()
            return nil
        } catch {
            return String(localized: "macOS did not shut this Mac down.")
        }
    }

    private static func pmset(_ verb: String, failure: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [verb]
        do {
            try process.run()
            return nil
        } catch {
            return failure
        }
    }

    private static func postKey(_ code: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// One command that a phone sent, for the list on the page.
public struct ControlRecord: Identifiable, Equatable {
    public var id = UUID()
    public var peerName: String
    public var action: String
    public var failure: String?
    public var date = Date()
}

@MainActor
public final class RemoteControlModel: ObservableObject {
    @Published public var allowed: Bool {
        didSet { UserDefaults.standard.set(allowed, forKey: "Nexus.remoteControlAllowed") }
    }
    @Published public private(set) var recent: [ControlRecord] = []
    @Published public var accessibility = MacControl.hasAccessibility

    public init() {
        allowed = UserDefaults.standard.object(forKey: "Nexus.remoteControlAllowed") as? Bool ?? true
    }

    public func note(_ action: String, from name: String, failure: String?) {
        recent.insert(ControlRecord(peerName: name, action: action, failure: failure), at: 0)
        if recent.count > 30 { recent.removeLast(recent.count - 30) }
        accessibility = MacControl.hasAccessibility
    }
}

public struct RemoteControlScreen: View {
    @ObservedObject var model: RemoteControlModel
    var phones: [FeaturePeer]

    public init(model: RemoteControlModel, phones: [FeaturePeer]) {
        self.model = model
        self.phones = phones
    }

    public var body: some View {
        Form {
            RemoteControlSections(model: model, phones: phones)
        }
        .formStyle(.grouped)
    }
}

/// The Remote control sections, to sit inside another Form such as Settings.
public struct RemoteControlSections: View {
    @ObservedObject var model: RemoteControlModel
    var phones: [FeaturePeer]

    public init(model: RemoteControlModel, phones: [FeaturePeer]) {
        self.model = model
        self.phones = phones
    }

    public var body: some View {
        Group {
            Section {
                Toggle("Let trusted phones control this Mac", isOn: $model.allowed)
            } header: {
                Text("Remote control")
            } footer: {
                Text("The Remote tab on a trusted iPhone or Android phone locks this Mac, puts it or its display to sleep, sets the volume, and plays, pauses, or skips in whatever app is playing. A trusted iPhone can also control the mouse and type on this Mac.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section("Permission") {
                HStack {
                    Label(
                        model.accessibility ? String(localized: "Accessibility is on.") : String(localized: "Accessibility is off: the media keys do not work."),
                        systemImage: model.accessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(model.accessibility ? Color.green : Color.orange)
                    Spacer()
                    if !model.accessibility {
                        Button("Allow…") {
                            MacControl.askAccessibility()
                        }
                    }
                }
            }
            Section("Phones") {
                if phones.isEmpty {
                    Text("No trusted phone with the remote is nearby.")
                        .foregroundStyle(.secondary)
                }
                ForEach(phones) { phone in
                    Label(phone.name, systemImage: "iphone")
                }
            }
            Section("Recent commands") {
                if model.recent.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                }
                ForEach(model.recent) { item in
                    HStack {
                        Text(item.action)
                        Spacer()
                        if let failure = item.failure {
                            Text(failure).foregroundStyle(.red).font(.caption)
                        }
                        Text("\(item.peerName) · \(item.date.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { model.accessibility = MacControl.hasAccessibility }
    }
}

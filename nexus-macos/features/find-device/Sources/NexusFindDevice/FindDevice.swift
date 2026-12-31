import NexusCore
import AVFoundation
import CoreAudio
import SwiftUI

public struct FindPeer: Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var platform: DevicePlatform
    public var isTablet: Bool

    public init(id: UUID, name: String, platform: DevicePlatform = .ios, isTablet: Bool = false) {
        self.id = id
        self.name = name
        self.platform = platform
        self.isTablet = isTablet
    }
}

public struct FindDeviceScreen: View {
    public var peers: [FindPeer]
    public var playingHere: Bool
    public var play: (UUID) -> Void
    public var stopRemote: (UUID) -> Void
    public var stopHere: () -> Void

    public init(peers: [FindPeer], playingHere: Bool, play: @escaping (UUID) -> Void, stopRemote: @escaping (UUID) -> Void, stopHere: @escaping () -> Void) {
        self.peers = peers
        self.playingHere = playingHere
        self.play = play
        self.stopRemote = stopRemote
        self.stopHere = stopHere
    }

    public var body: some View {
        Form {
            if playingHere {
                Section {
                    HStack {
                        Label("This Mac is playing a sound.", systemImage: "speaker.wave.3.fill")
                            .symbolEffect(.variableColor.iterative, isActive: true)
                        Spacer()
                        Button("Stop", action: stopHere)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            Section {
                if peers.isEmpty {
                    Label("No trusted device is nearby.", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(peers) { peer in
                        HStack {
                            Label {
                                Text(peer.name)
                            } icon: {
                                PlatformMark(peer.platform, isTablet: peer.isTablet)
                                    .frame(width: 18, height: 18)
                                    .foregroundStyle(.tint)
                            }
                            Spacer()
                            Button("Stop") { stopRemote(peer.id) }
                            Button("Play Sound", systemImage: "speaker.wave.2.fill") { play(peer.id) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            } header: {
                Text("Nearby devices")
            } footer: {
                Text("Play a sound on a trusted device that is nearby. This Mac does not search for itself.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

public final class FindAlarm {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private var attached = false
    public private(set) var playing = false

    public init() {}

    public func play() {
        stop()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(FindTone.samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        FindTone.samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData?[0].update(from: source.baseAddress!, count: source.count)
        }
        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            attached = true
        }
        chooseSpeakers()
        do {
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
                DispatchQueue.main.async { self?.playing = false }
            }
            // The old play() raises an Objective-C exception when the output route fails. The 27+ API
            // returns that failure here instead of leaving a Swift task with a damaged executor.
            if #available(macOS 27.0, *) {
                try player.playAudio()
            } else {
                player.play()
            }
            playing = true
        } catch {
            stop()
        }
    }

    public func stop() {
        player.stop()
        engine.stop()
        playing = false
    }

    private func chooseSpeakers() {
        guard let unit = engine.outputNode.audioUnit else { return }
        var device = FindTone.speakerDevice()
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
    }
}

public enum FindTone {
    public static let samples: [Float] = {
        let rate = 48_000
        let count = rate * 20
        var out = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / Double(rate)
            let cycle = time.truncatingRemainder(dividingBy: 0.6)
            guard cycle < 0.22 else { continue }
            let low = sin(2 * Double.pi * 880 * time)
            let high = sin(2 * Double.pi * 3520 * time)
            out[index] = Float(low * 0.62 + high * 0.33)
        }
        return out
    }()

    static func speakerDevice() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return defaultOutput()
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else {
            return defaultOutput()
        }
        let outputs = devices.filter(hasOutput).map { Output(id: $0, transport: transport($0), name: name($0)) }
        return pick(outputs, defaultOutput: defaultOutput())
    }

    public struct Output: Equatable {
        public var id: AudioDeviceID
        public var transport: UInt32
        public var name: String

        public init(id: AudioDeviceID, transport: UInt32, name: String) {
            self.id = id
            self.transport = transport
            self.name = name
        }
    }

    /// The Mac's own speakers first, so the sound is heard where the Mac is even when the output goes to
    /// a monitor or headphones. Then the default output, then any output that is not virtual. The first
    /// output in the system list is often an HDMI monitor without speakers.
    public static func pick(_ outputs: [Output], defaultOutput: AudioDeviceID) -> AudioDeviceID {
        let real = outputs.filter { $0.transport != kAudioDeviceTransportTypeVirtual && !$0.name.localizedCaseInsensitiveContains("Nexus") }
        if let builtIn = real.first(where: { $0.transport == kAudioDeviceTransportTypeBuiltIn }) { return builtIn.id }
        if real.contains(where: { $0.id == defaultOutput }) || real.isEmpty { return defaultOutput }
        return real[0].id
    }

    private static func transport(_ device: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return value
    }

    private static func defaultOutput() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }

    private static func hasOutput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func name(_ device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, let value else { return "" }
        return value.takeRetainedValue() as String
    }
}

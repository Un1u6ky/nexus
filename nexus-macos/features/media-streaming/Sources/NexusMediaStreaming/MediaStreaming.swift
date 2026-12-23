import AVFoundation
import CoreMedia
import NexusCore
import NexusDeviceControl
import ScreenCaptureKit
import SwiftUI

/// Turns Core Audio float samples into the Int16 interleaved PCM the stream carries.
public enum PCMPack {
    public static func int16(_ value: Float) -> Int16 {
        let clipped = max(-1, min(1, value))
        return Int16((clipped * 32767).rounded())
    }

    /// Interleaves planar channels: L R L R …, little-endian.
    public static func interleave(_ channels: [[Float]]) -> Data {
        guard let frames = channels.first?.count, frames > 0 else { return Data() }
        var data = Data(count: frames * channels.count * 2)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            for frame in 0..<frames {
                for (index, channel) in channels.enumerated() {
                    let sample = frame < channel.count ? channel[frame] : 0
                    out[frame * channels.count + index] = int16(sample).littleEndian
                }
            }
        }
        return data
    }
}

/// Captures what this Mac plays, without Nexus's own sounds, and hands it on as 48 kHz stereo PCM.
/// It uses ScreenCaptureKit, so macOS asks for Screen Recording the first time.
public final class SystemSoundCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public static let sampleRate: UInt32 = 48_000
    public static let channels: UInt16 = 2
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "nexus.media-streaming.capture")
    public var onSamples: ((UInt64, Data) -> Void)?
    public var onStop: ((String) -> Void)?

    public override init() {}

    public func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw CaptureError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = Int(Self.sampleRate)
        configuration.channelCount = Int(Self.channels)
        configuration.excludesCurrentProcessAudio = true
        // The picture is not used. A tiny, slow one keeps the stream cheap.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    public func stop() {
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, buffer.isValid, let format = buffer.formatDescription?.audioStreamBasicDescription else { return }
        let time = buffer.presentationTimeStamp
        let micros = time.isValid ? UInt64(max(0, time.seconds * 1_000_000)) : 0
        guard format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else { return }
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        var channels: [[Float]] = []
        try? buffer.withAudioBufferList { list, _ in
            if planar {
                for audio in list {
                    guard let data = audio.mData else { continue }
                    let count = Int(audio.mDataByteSize) / MemoryLayout<Float>.size
                    channels.append(Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)))
                }
            } else if let audio = list.first, let data = audio.mData {
                let width = Int(max(1, audio.mNumberChannels))
                let count = Int(audio.mDataByteSize) / MemoryLayout<Float>.size / width
                let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count * width)
                channels = (0..<width).map { index in stride(from: index, to: samples.count, by: width).map { samples[$0] } }
            }
        }
        if channels.count == 1 { channels.append(channels[0]) }
        guard channels.count >= 2 else { return }
        let packed = PCMPack.interleave(Array(channels.prefix(2)))
        if !packed.isEmpty { onSamples?(micros, packed) }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onStop?(error.localizedDescription)
    }

    enum CaptureError: LocalizedError {
        case noDisplay
        var errorDescription: String? { String(localized: "This Mac has no display to capture sound from.") }
    }
}

/// When to mute this Mac and when to bring its mute state back, around the stream that plays its sound on a phone.
public enum StreamMute {
    public enum Step: Equatable {
        case none
        case mute(remember: Bool)
        case restore(Bool)
    }

    /// `remembered` is the mute state saved when Nexus muted the Mac, nil when Nexus has not muted it.
    public static func step(playing: Bool, enabled: Bool, remembered: Bool?, current: Bool) -> Step {
        if playing, enabled, remembered == nil { return .mute(remember: current) }
        if let remembered, !(playing && enabled) { return .restore(remembered) }
        return .none
    }
}

/// Int16 little-endian interleaved PCM from the stream into the float planes AVAudioEngine plays.
public enum PCMUnpack {
    public static func planes(_ data: Data, channels: Int) -> [[Float]] {
        guard channels > 0 else { return [] }
        let frames = data.count / 2 / channels
        var planes = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
        data.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Int16.self)
            for frame in 0..<frames {
                for channel in 0..<channels {
                    planes[channel][frame] = Float(Int16(littleEndian: values[frame * channels + channel])) / 32768
                }
            }
        }
        return planes
    }
}

/// Plays the sound an iPhone sends from its screen broadcast, through this Mac's current output.
public final class PhoneSoundPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var queued: TimeInterval = 0
    private var started = false
    private let lock = NSLock()
    /// Sound waits this long before it starts, and older sound is dropped once this much piles up.
    public static let startAfter: TimeInterval = 0.12
    public static let dropAbove: TimeInterval = 0.45

    public init() {
        engine.attach(node)
    }

    @discardableResult
    public func open(sampleRate: UInt32, channels: UInt32) -> Bool {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(max(1, channels))) else { return false }
        stop()
        engine.connect(node, to: engine.mainMixerNode, format: format)
        self.format = format
        do {
            try engine.start()
            return true
        } catch {
            return false
        }
    }

    public func push(_ data: Data) {
        guard let format else { return }
        let planes = PCMUnpack.planes(data, channels: Int(format.channelCount))
        guard let frames = planes.first?.count, frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        for (index, plane) in planes.enumerated() {
            plane.withUnsafeBufferPointer { buffer.floatChannelData?[index].update(from: $0.baseAddress!, count: frames) }
        }
        let length = Double(frames) / format.sampleRate
        lock.lock()
        if queued > Self.dropAbove {
            node.stop()
            queued = 0
            started = false
        }
        queued += length
        let begin = !started && queued >= Self.startAfter
        if begin { started = true }
        lock.unlock()
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queued = max(0, self.queued - length)
            self.lock.unlock()
        }
        if begin { node.play() }
    }

    public func stop() {
        node.stop()
        engine.stop()
        engine.disconnectNodeOutput(node)
        format = nil
        lock.lock()
        queued = 0
        started = false
        lock.unlock()
    }
}

@MainActor
public final class MediaStreamingModel: ObservableObject {
    @Published public var phone: UUID?
    @Published public private(set) var playing: UUID?
    @Published public var status: String?
    @Published public var muteHere: Bool {
        didSet {
            UserDefaults.standard.set(muteHere, forKey: "Nexus.streamMuteHere")
            applyMute()
        }
    }
    /// True once the capture runs, so the switch can mute and unmute a stream that already plays.
    private var capturing = false
    private var starting = false
    private let capture = SystemSoundCapture()
    private let phoneSound = PhoneSoundPlayer()
    private let webLock = NSLock()
    private var webSend: ((UInt64, Data) -> Void)?
    private var webFailed: ((String) -> Void)?
    /// The browser listening to this Mac asked to mute the speakers here.
    private var webMute = false
    /// The phone whose sound plays on this Mac now, by name.
    @Published public private(set) var hearing: String?
    @Published public var hearingStatus: String?
    private var wasMuted: Bool?
    /// Opens the stream to a phone and gives back whether it started.
    public var open: ((UUID) -> Bool)?
    public var sendSamples: ((UInt64, Data) -> Void)?
    public var close: (() -> Void)?

    public init() {
        muteHere = UserDefaults.standard.bool(forKey: "Nexus.streamMuteHere")
        capture.onSamples = { [weak self] time, data in
            guard let self else { return }
            // The same capture feeds a phone and browsers listening to the computer's sound.
            self.webLock.lock()
            let web = self.webSend
            self.webLock.unlock()
            if self.playing != nil {
                self.sendSamples?(time, data)
            }
            web?(time, data)
        }
        capture.onStop = { [weak self] reason in
            Task { @MainActor in self?.ended(reason) }
        }
    }

    public func start(_ phone: UUID) {
        guard playing == nil, open?(phone) == true else { return }
        playing = phone
        status = String(localized: "Starting…")
        if capturing {
            applyMute()
            return
        }
        startCapture()
    }

    /// Adds a browser as a listener to the computer's sound capture, sharing it with a phone when it runs.
    public func startWebSound(send: @escaping (UInt64, Data) -> Void, failed: @escaping (String) -> Void) {
        webLock.lock()
        webSend = send
        webFailed = failed
        webMute = false
        webLock.unlock()
        if capturing || starting {
            applyMute()
            return
        }
        startCapture()
    }

    /// Mutes this Mac while a browser listens to its sound, when the browser's switch is on.
    public func setWebMute(_ on: Bool) {
        webLock.lock()
        webMute = on
        webLock.unlock()
        applyMute()
    }

    /// Removes the browser listener; the capture keeps running for a phone and stops otherwise.
    public func stopWebSound() {
        webLock.lock()
        webSend = nil
        webFailed = nil
        webMute = false
        webLock.unlock()
        if playing == nil {
            starting = false
            if capturing {
                capture.stop()
                capturing = false
            }
        }
        applyMute()
    }

    private func startCapture() {
        guard !capturing, !starting else { return }
        starting = true
        Task {
            do {
                try await capture.start()
                starting = false
                capturing = true
                status = nil
                applyMute()
            } catch {
                starting = false
                captureFailed(String(localized: "macOS did not allow sound capture. Allow Nexus in System Settings › Privacy & Security › Screen & System Audio Recording."))
            }
        }
    }

    private func captureFailed(_ message: String) {
        if playing != nil {
            close?()
            ended(message)
            return
        }
        capture.stop()
        capturing = false
        starting = false
        webLock.lock()
        let failed = webFailed
        webSend = nil
        webFailed = nil
        webMute = false
        webLock.unlock()
        applyMute()
        failed?(message)
    }

    /// Mutes this Mac while its sound plays on the phone and the switch is on, and brings the earlier
    /// state back when the switch goes off or the stream ends. The browser listening to this Mac can
    /// ask for the same mute through its own switch. The switch works on a running stream.
    private func applyMute() {
        webLock.lock()
        let listening = webSend != nil
        let browserMute = webMute
        webLock.unlock()
        let muted = (playing != nil && muteHere) || (listening && browserMute)
        let step = StreamMute.step(playing: capturing && muted, enabled: true, remembered: wasMuted, current: SystemVolume.muted ?? false)
        switch step {
        case .mute(let remember):
            wasMuted = remember
            SystemVolume.setMuted(true)
        case .restore(let muted):
            SystemVolume.setMuted(muted)
            wasMuted = nil
        case .none:
            break
        }
    }

    /// An iPhone started its screen broadcast to this Mac.
    public func phoneOpened(sampleRate: UInt32, channels: UInt32, from name: String) {
        if playing != nil { ended(String(localized: "The phone started sending its own sound.")) }
        hearing = phoneSound.open(sampleRate: sampleRate, channels: channels) ? name : nil
        hearingStatus = hearing == nil ? String(localized: "macOS did not start the sound.") : nil
    }

    public func phoneSamples(_ data: Data) {
        phoneSound.push(data)
    }

    public func phoneStopped(_ reason: String?) {
        phoneSound.stop()
        hearing = nil
        if let reason, !reason.isEmpty, reason != "stop" { hearingStatus = String(localized: String.LocalizationValue(reason)) }
    }

    /// Ends the phone's sound from this side. The broadcast on the phone stops with it.
    public func stopHearing() {
        close?()
        phoneStopped(nil)
    }

    public func stop() {
        close?()
        let hadPhone = playing != nil
        playing = nil
        status = nil
        let webActive: Bool = {
            webLock.lock()
            defer { webLock.unlock() }
            return webSend != nil
        }()
        if !webActive {
            starting = false
            capture.stop()
            capturing = false
        }
        if hadPhone { applyMute() }
    }

    /// The stream ended, here or on the phone, or the capture failed.
    public func ended(_ reason: String?) {
        let hadPhone = playing != nil
        capture.stop()
        capturing = false
        starting = false
        if hadPhone {
            playing = nil
            applyMute()
            if let reason, reason != "stop" { status = reason }
        }
        webLock.lock()
        let failed = webFailed
        webSend = nil
        webFailed = nil
        webMute = false
        webLock.unlock()
        applyMute()
        if let failed {
            failed(reason ?? "stop")
        }
    }
}

public struct MediaStreamingScreen: View {
    var phones: [FeaturePeer]
    @ObservedObject var model: MediaStreamingModel

    public init(phones: [FeaturePeer], model: MediaStreamingModel) {
        self.phones = phones
        self.model = model
    }

    private var chosen: FeaturePeer? { phones.first { $0.id == model.phone } ?? phones.first }

    public var body: some View {
        Form {
            Section {
                if phones.isEmpty {
                    Label("No trusted phone is nearby.", systemImage: "iphone.slash")
                        .foregroundStyle(.secondary)
                } else {
                    if phones.count > 1 {
                        Picker("Phone", selection: Binding(get: { chosen?.id }, set: { model.phone = $0 })) {
                            ForEach(phones) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .disabled(model.playing != nil)
                    }
                    HStack {
                        if model.playing != nil {
                            Label("Playing on \(chosen?.name ?? "the phone")", systemImage: "speaker.wave.3.fill")
                                .symbolEffect(.variableColor.iterative, isActive: true)
                        }
                        Spacer()
                        if model.playing != nil {
                            Button("Stop", systemImage: "stop.fill", action: model.stop)
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button("Play This Mac's Sound", systemImage: "play.fill") {
                                if let id = chosen?.id { model.start(id) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                if let status = model.status {
                    Text(status).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Mute this Mac while the phone plays", isOn: $model.muteHere)
                    Text("The volume comes back when the stream stops.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Sound on the phone")
            } footer: {
                Text("What this Mac plays goes to the phone, so the phone and its headphones work as a speaker on the same network. Nexus's own sounds stay here. It needs Screen & System Audio Recording, as Remote desktop does. The phone keeps playing in the background and shows play and pause on its lock screen.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                if let name = model.hearing {
                    HStack {
                        Label("Playing the sound of \(name)", systemImage: "iphone.radiowaves.left.and.right")
                            .symbolEffect(.variableColor.iterative, isActive: true)
                        Spacer()
                        Button("Stop", systemImage: "stop.fill", action: model.stopHearing)
                    }
                } else {
                    Label("Nothing is playing from a phone.", systemImage: "iphone")
                        .foregroundStyle(.secondary)
                }
                if let status = model.hearingStatus {
                    Text(status).foregroundStyle(.secondary)
                }
            } header: {
                Text("Phone sound on this Mac")
            } footer: {
                Text("On an iPhone or an Android phone, open the Media tab in Nexus, pick this Mac, and start sending. The sound of the phone's apps plays here. iOS keeps Apple Music, Netflix, and other protected sound out of it; Android sends only apps that allow it.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }
}

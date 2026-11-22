import AVFoundation
import CoreAudio
import Foundation

public enum TransferCue: String, CaseIterable {
    case sending
    case sent
    case receiving
    case received

    public var hertz: Double {
        switch self {
        case .sending: return 523
        case .sent: return 659
        case .receiving: return 392
        case .received: return 330
        }
    }

    public var taps: Int {
        switch self {
        case .sending, .receiving: return 1
        case .sent, .received: return 2
        }
    }

    public static func samples(_ cue: TransferCue) -> [Float] {
        let rate = 48_000.0
        let gap = 0.15
        let count = Int((0.24 + gap * Double(max(cue.taps - 1, 0))) * rate)
        var output = [Float](repeating: 0, count: count)
        let length = Int(0.24 * rate)
        for tap in 0..<cue.taps {
            let begin = Int(Double(tap) * gap * rate)
            let level: Float = tap == 0 ? 0.92 : 0.62
            for index in 0..<length {
                let time = Double(index) / rate
                let body = exp(-time * 16)
                let click = exp(-time * 46)
                let sample = sin(2 * Double.pi * cue.hertz * time) * body + sin(2 * Double.pi * cue.hertz * 2.5 * time) * click * 0.28
                let slot = begin + index
                if slot < output.count {
                    output[slot] += Float(sample) * level
                }
            }
        }
        return output
    }

    /// A second tap of the same cue inside this window is dropped so a burst of events does not stack.
    public static func accepts(previous: Date?, now: Date) -> Bool {
        guard let previous else { return true }
        return now.timeIntervalSince(previous) >= 0.35
    }
}

public enum TransferChime {
    private static let engine = AVAudioEngine()
    private static let player = AVAudioPlayerNode()
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private static var attached = false
    private static var last: [TransferCue: Date] = [:]

    public static func sending() { play(.sending) }
    public static func sent() { play(.sent) }
    public static func receiving() { play(.receiving) }
    public static func received() { play(.received) }

    private static func play(_ cue: TransferCue) {
        let now = Date()
        guard TransferCue.accepts(previous: last[cue], now: now) else { return }
        last[cue] = now
        let samples = TransferCue.samples(cue)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData?[0].update(from: source.baseAddress!, count: source.count)
        }
        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            attached = true
        }
        engine.mainMixerNode.outputVolume = 1
        if let unit = engine.outputNode.audioUnit {
            var device = speakers()
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        if !engine.isRunning {
            try? engine.start()
        }
        player.scheduleBuffer(buffer, at: nil, options: [])
        player.play()
    }

    private static func speakers() -> AudioDeviceID {
        let current = output(kAudioHardwarePropertyDefaultOutputDevice)
        if !name(current).localizedCaseInsensitiveContains("Nexus Microphone") {
            return current
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return current }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return current }
        return devices.first { hasOutput($0) && !name($0).localizedCaseInsensitiveContains("Nexus Microphone") } ?? current
    }

    private static func output(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }

    private static func hasOutput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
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

public enum TransferProgressText {
    public static func eta(_ seconds: Double) -> String {
        if seconds < 60 { return String(localized: "\(Int(seconds.rounded())) s left") }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return String(localized: "\(minutes) min left") }
        return String(localized: "\(minutes / 60) h \(minutes % 60) min left")
    }
}

public enum SendOfferText {
    public static func paths(from url: URL) -> [String] {
        guard url.scheme == "nexus-send" else { return [] }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.filter { $0.name == "path" }.compactMap(\.value)
    }

    /// A nexus-send link is taken only from a process inside this app's own bundle: the Finder extension.
    public static func trustedSender(_ sender: String?, app: String) -> Bool {
        guard let sender, !app.isEmpty else { return false }
        let bundle = URL(fileURLWithPath: app).standardizedFileURL.resolvingSymlinksInPath().path
        let process = URL(fileURLWithPath: sender).standardizedFileURL.resolvingSymlinksInPath().path
        return process.hasPrefix(bundle.hasSuffix("/") ? bundle : bundle + "/")
    }

    public static func keepMain(userRequested: Bool, mainVisible: Bool) -> Bool {
        userRequested && mainVisible
    }

    public static func title(paths: [String]) -> String {
        if paths.count == 1 {
            return URL(fileURLWithPath: paths[0]).lastPathComponent
        }
        if paths.isEmpty { return "" }
        return String(localized: "\(paths.count) items")
    }

    /// Decimal units and a dot, the same as every other Nexus app, whatever the system language.
    public static func sizeLabel(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes < 1_000 { return "\(bytes) B" }
        if bytes < 1_000_000 { return String(format: "%.1f KB", value / 1_000) }
        if bytes < 1_000_000_000 { return String(format: "%.1f MB", value / 1_000_000) }
        return String(format: "%.2f GB", value / 1_000_000_000)
    }

    public static func detail(platform: String, trusted: Bool) -> String {
        trusted ? "\(platform) · Trusted" : platform
    }
}

import AVFoundation
import CoreAudio
import Foundation

enum TransferChime {
    private static let engine = AVAudioEngine()
    private static let player = AVAudioPlayerNode()
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private static var attached = false
    private static var last: [Cue: Date] = [:]

    static func sending() {
        play(.sending)
    }

    static func sent() {
        play(.sent)
    }

    static func receiving() {
        play(.receiving)
    }

    static func received() {
        play(.received)
    }

    private static func play(_ cue: Cue) {
        let now = Date()
        if let previous = last[cue], now.timeIntervalSince(previous) < 0.35 { return }
        last[cue] = now
        let samples = Bubble.samples(cue)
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
            var device = Bubble.speakers()
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        if !engine.isRunning {
            try? engine.start()
        }
        player.scheduleBuffer(buffer, at: nil, options: [])
        player.play()
    }
}

private enum Cue {
    case sending
    case sent
    case receiving
    case received
}

private enum Bubble {
    static func samples(_ cue: Cue) -> [Float] {
        switch cue {
        case .sending:
            return pulse(hz: 523, taps: 1)
        case .sent:
            return pulse(hz: 659, taps: 2)
        case .receiving:
            return pulse(hz: 392, taps: 1)
        case .received:
            return pulse(hz: 330, taps: 2)
        }
    }

    /// A short damped knock in the manner of the iOS Impulse tone, not a copy of it.
    private static func pulse(hz: Double, taps: Int) -> [Float] {
        let rate = 48_000.0
        let gap = 0.15
        let count = Int((0.24 + gap * Double(max(taps - 1, 0))) * rate)
        var output = [Float](repeating: 0, count: count)
        let length = Int(0.24 * rate)
        for tap in 0..<taps {
            let begin = Int(Double(tap) * gap * rate)
            let level: Float = tap == 0 ? 0.92 : 0.62
            for index in 0..<length {
                let time = Double(index) / rate
                let body = exp(-time * 16)
                let click = exp(-time * 46)
                let sample = sin(2 * Double.pi * hz * time) * body + sin(2 * Double.pi * hz * 2.5 * time) * click * 0.28
                let slot = begin + index
                if slot < output.count {
                    output[slot] += Float(sample) * level
                }
            }
        }
        return output
    }

    static func speakers() -> AudioDeviceID {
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

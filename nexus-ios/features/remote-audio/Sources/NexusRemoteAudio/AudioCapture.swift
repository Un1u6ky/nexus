import AVFoundation
import Foundation

/// Microphone captured as 48 kHz mono PCM in blocks of about 20 ms.
/// The capture session starts off the main thread. AVCaptureSession.startRunning()
/// can block for a long time and freeze the app, so this uses the audio engine instead.
final class RemoteAudioCapture {
    typealias Send = (UInt64, Data) -> Void

    private var engine = AVAudioEngine()
    private let control = DispatchQueue(label: "nexus.audio.control")
    private let samples = DispatchQueue(label: "nexus.audio.samples")
    private let state = NSLock()
    private var generation = 0
    private var clockStart: Double?
    private var pending = Data()
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)
    private var send: Send?
    private var ready: (() -> Void)?
    private var readySent = false
    private var tapped = false

    func start(send: @escaping Send, ready: @escaping () -> Void, failed: @escaping (String) -> Void) {
        state.lock()
        generation += 1
        let token = generation
        readySent = false
        state.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self else { return }
            self.state.lock()
            let expired = self.generation == token && !self.readySent
            self.state.unlock()
            guard expired else { return }
            failed(String(localized: "The microphone took too long to start."))
        }
        Task.detached { [weak self] in
            let allowed = await Self.allowed(.audio)
            guard let self else { return }
            self.control.async {
                self.state.lock()
                let current = self.generation == token
                self.state.unlock()
                guard current else { return }
                guard allowed else {
                    DispatchQueue.main.async {
                        failed(String(localized: "Microphone access was denied."))
                    }
                    return
                }
                self.send = send
                self.ready = ready
                do {
                    try self.configure()
                    self.state.lock()
                    let stillCurrent = self.generation == token
                    self.state.unlock()
                    guard stillCurrent else {
                        self.tearDown()
                        return
                    }
                    self.emitReady()
                } catch {
                    self.tearDown()
                    DispatchQueue.main.async {
                        failed(String(localized: "The microphone could not start."))
                    }
                }
            }
        }
    }

    func stop() {
        control.async {
            self.state.lock()
            self.generation += 1
            self.state.unlock()
            self.tearDown()
        }
    }

    private func configure() throws {
        let session = AVAudioSession.sharedInstance()
        // No Bluetooth hands-free: a Windows PC that keeps the iPhone linked over classic Bluetooth (for Lock when
        // away, calls, or music) is a hands-free device to iOS, and with .allowBluetoothHFP the input became that
        // PC's link, which gives no audio, so the start failed with "The microphone could not start." This is the
        // phone's own microphone, so the built-in one is asked for.
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setPreferredSampleRate(48_000)
        try session.setActive(true)
        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        engine.stop()
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioCaptureError.unavailable }
        input.installTap(onBus: 0, bufferSize: 960, format: format) { [weak self] buffer, time in
            guard let self else { return }
            let copy = self.copyBuffer(buffer)
            let seconds = time.isSampleTimeValid && time.sampleRate > 0 ? Double(time.sampleTime) / time.sampleRate : 0
            self.samples.async {
                self.deliver(copy, seconds: seconds)
            }
        }
        tapped = true
        engine.prepare()
        try engine.start()
    }

    private func tearDown() {
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        engine.stop()
        send = nil
        ready = nil
        state.lock()
        readySent = false
        state.unlock()
        pending.removeAll()
        clockStart = nil
        converter = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func deliver(_ buffer: AVAudioPCMBuffer?, seconds: Double) {
        guard let buffer, let pcm = pcm16(buffer) else { return }
        pending.append(pcm)
        let block = 960 * MemoryLayout<Int16>.size
        while pending.count >= block {
            let chunk = pending.prefix(block)
            pending.removeFirst(block)
            send?(timestamp(seconds), Data(chunk))
        }
    }

    private func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = buffer.format
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        if format.commonFormat == .pcmFormatInt16, let source = buffer.int16ChannelData, let dest = copy.int16ChannelData {
            dest[0].update(from: source[0], count: frames * max(channels, 1))
            return copy
        }
        guard format.commonFormat == .pcmFormatFloat32, let source = buffer.floatChannelData, let dest = copy.floatChannelData else { return nil }
        if format.isInterleaved || channels <= 1 {
            dest[0].update(from: source[0], count: frames * max(channels, 1))
            return copy
        }
        for channel in 0..<channels {
            dest[channel].update(from: source[channel], count: frames)
        }
        return copy
    }

    private func pcm16(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard let outputFormat else { return nil }
        let source = buffer.format
        if source.sampleRate == 48_000, source.channelCount == 1, source.commonFormat == .pcmFormatInt16, let channel = buffer.int16ChannelData {
            return Data(bytes: channel[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
        }
        if converter == nil || converterInput != source {
            converter = AVAudioConverter(from: source, to: outputFormat)
            converterInput = source
        }
        guard let converter else { return nil }
        let ratio = outputFormat.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0, let channel = output.int16ChannelData else { return nil }
        return Data(bytes: channel[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }

    private func timestamp(_ seconds: Double) -> UInt64 {
        if clockStart == nil { clockStart = seconds }
        let delta = seconds - (clockStart ?? seconds)
        guard delta.isFinite, delta > 0 else { return 0 }
        return UInt64(delta * 1_000_000)
    }

    private func emitReady() {
        state.lock()
        if readySent {
            state.unlock()
            return
        }
        readySent = true
        let notify = ready
        state.unlock()
        DispatchQueue.main.async {
            notify?()
        }
    }

    private static func allowed(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: media) { continuation.resume(returning: $0) }
            }
        default:
            return false
        }
    }
}

private enum AudioCaptureError: Error {
    case unavailable
}

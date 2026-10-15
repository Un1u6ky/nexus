import AVFoundation
import CoreMedia

/// Microphone captured as 48 kHz mono PCM in blocks of about 20 ms.
final class RemoteAudioCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    typealias Send = (UInt64, Data) -> Void

    private let session = AVCaptureSession()
    private let control = DispatchQueue(label: "nexus.audio.control")
    private let samples = DispatchQueue(label: "nexus.audio.samples")
    private let state = NSLock()
    private var generation = 0
    private var clockStart: CMTime?
    private var pending = Data()
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)
    private var send: Send?
    private var ready: (() -> Void)?
    private var readySent = false

    func start(send: @escaping Send, ready: @escaping () -> Void, failed: @escaping (String) -> Void) {
        state.lock()
        generation += 1
        let token = generation
        state.unlock()
        Task {
            let allowed = await Self.allowed(.audio)
            self.control.async {
                self.state.lock()
                let current = self.generation == token
                self.state.unlock()
                guard current else { return }
                guard allowed else {
                    DispatchQueue.main.async {
                        failed("Microphone access was denied.")
                    }
                    return
                }
                self.send = send
                self.ready = ready
                do {
                    try self.configure()
                    self.session.startRunning()
                    self.emitReady()
                } catch {
                    self.tearDownLocked()
                    DispatchQueue.main.async {
                        failed("The microphone could not start.")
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
            self.tearDownLocked()
        }
    }

    private func configure() throws {
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        defer { session.commitConfiguration() }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw AudioCaptureError.unavailable }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw AudioCaptureError.unavailable }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: samples)
        guard session.canAddOutput(output) else { throw AudioCaptureError.unavailable }
        session.addOutput(output)
    }

    private func tearDownLocked() {
        if session.isRunning {
            session.stopRunning()
        }
        send = nil
        ready = nil
        readySent = false
        pending.removeAll()
        clockStart = nil
        converter = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pcm = pcm16(sampleBuffer) else { return }
        pending.append(pcm)
        let block = 960 * MemoryLayout<Int16>.size
        while pending.count >= block {
            let chunk = pending.prefix(block)
            pending.removeFirst(block)
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            send?(timestamp(pts), Data(chunk))
        }
    }

    private func pcm16(_ sample: CMSampleBuffer) -> Data? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let source = AVAudioFormat(cmAudioFormatDescription: description)
        guard let outputFormat else { return nil }
        if source.sampleRate == 48_000, source.channelCount == 1, source.commonFormat == .pcmFormatInt16 {
            return Self.blockBytes(sample)
        }
        if converter == nil || converterInput != source {
            converter = AVAudioConverter(from: source, to: outputFormat)
            converterInput = source
        }
        guard let converter else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        guard Self.copyPCM(sample, into: input) else { return nil }
        let ratio = outputFormat.sampleRate / source.sampleRate
        let capacity = AVAudioFrameCount(Double(frames) * ratio) + 32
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
            return input
        }
        guard error == nil, output.frameLength > 0, let channel = output.int16ChannelData else { return nil }
        return Data(bytes: channel[0], count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }

    private func timestamp(_ pts: CMTime) -> UInt64 {
        if clockStart == nil { clockStart = pts }
        guard let clockStart else { return 0 }
        let seconds = CMTimeGetSeconds(CMTimeSubtract(pts, clockStart))
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64(seconds * 1_000_000)
    }

    private func emitReady() {
        guard !readySent, let ready else { return }
        readySent = true
        DispatchQueue.main.async {
            ready()
        }
    }

    private static func blockBytes(_ sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
              let pointer, length > 0 else { return nil }
        return Data(bytes: pointer, count: length)
    }

    private static func copyPCM(_ sample: CMSampleBuffer, into buffer: AVAudioPCMBuffer) -> Bool {
        guard let bytes = blockBytes(sample) else { return false }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        return bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            if buffer.format.commonFormat == .pcmFormatInt16, let dest = buffer.int16ChannelData {
                let count = min(frames * max(channels, 1), bytes.count / MemoryLayout<Int16>.size)
                dest[0].update(from: base.assumingMemoryBound(to: Int16.self), count: count)
                return true
            }
            guard buffer.format.commonFormat == .pcmFormatFloat32, let dest = buffer.floatChannelData else { return false }
            let source = base.assumingMemoryBound(to: Float.self)
            let available = bytes.count / MemoryLayout<Float>.size
            if buffer.format.isInterleaved || channels <= 1 {
                dest[0].update(from: source, count: min(frames * max(channels, 1), available))
                return true
            }
            for channel in 0..<channels {
                for frame in 0..<frames {
                    let index = frame * channels + channel
                    if index < available {
                        dest[channel][frame] = source[index]
                    }
                }
            }
            return true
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

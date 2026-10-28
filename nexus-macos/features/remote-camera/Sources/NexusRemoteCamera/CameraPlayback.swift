import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

public final class RemoteCameraPlayback: @unchecked Sendable {
    private let frames: CameraFrames
    private let decoder: H264Decoder

    public init() {
        let frames = CameraFrames()
        self.frames = frames
        decoder = H264Decoder(frames: frames)
    }

    public func decode(bytes: Data, timestampUs: UInt64, keyframe: Bool) {
        decoder.decode(bytes, timestampUs: timestampUs, keyframe: keyframe)
    }

    public func reset() {
        decoder.reset()
    }

    public func arm() {
        decoder.arm()
    }

    public func latestFrame() -> CVPixelBuffer? {
        frames.load()
    }
}

final class CameraFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?

    func store(_ buffer: CVPixelBuffer) {
        lock.lock()
        self.buffer = buffer
        lock.unlock()
    }

    func clear() {
        lock.lock()
        buffer = nil
        lock.unlock()
    }

    func load() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

private final class CameraDecodeContext {
    weak var decoder: H264Decoder?
    let token: UInt64

    init(decoder: H264Decoder, token: UInt64) {
        self.decoder = decoder
        self.token = token
    }
}

private final class H264Decoder: @unchecked Sendable {
    private let frames: CameraFrames
    private let queue = DispatchQueue(label: "nexus.camera.decode")
    private let state = NSLock()
    private var generation: UInt64 = 0
    private var accepting = true
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var context: Unmanaged<CameraDecodeContext>?

    init(frames: CameraFrames) {
        self.frames = frames
    }

    func decode(_ annexB: Data, timestampUs: UInt64, keyframe: Bool) {
        state.lock()
        let open = accepting
        state.unlock()
        guard open else { return }
        let bytes = annexB
        queue.async { [weak self] in
            self?.decodeNow(bytes, timestampUs: timestampUs, keyframe: keyframe)
        }
    }

    /// Drop every frame already queued and the picture other apps are still showing.
    func reset() {
        state.lock()
        generation &+= 1
        accepting = false
        state.unlock()
        frames.clear()
        SystemCamera.clear()
        queue.async { [weak self] in
            self?.resetNow()
        }
    }

    func arm() {
        state.lock()
        accepting = true
        state.unlock()
    }

    private func decodeNow(_ annexB: Data, timestampUs: UInt64, keyframe: Bool) {
        state.lock()
        let open = accepting
        let token = generation
        state.unlock()
        guard open else { return }
        let nals = AnnexB.units(annexB)
        guard !nals.isEmpty else { return }
        let sets = nals.filter { let kind = AnnexB.kind($0); return kind == 7 || kind == 8 }
        if !sets.isEmpty, !install(sets) {
            return
        }
        let slices = nals.filter { let kind = AnnexB.kind($0); return kind != 6 && kind != 7 && kind != 8 && kind != 9 }
        state.lock()
        let format = self.format
        let session = self.session
        state.unlock()
        guard let format, let session, !slices.isEmpty else { return }
        state.lock()
        let still = accepting && generation == token
        state.unlock()
        guard still, let sample = Self.sample(slices, format: format, timestampUs: timestampUs) else { return }
        var flags = VTDecodeInfoFlags()
        VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], frameRefcon: nil, infoFlagsOut: &flags)
    }

    private func resetNow() {
        state.lock()
        generation &+= 1
        let session = self.session
        self.session = nil
        format = nil
        state.unlock()
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        releaseContext()
        frames.clear()
        SystemCamera.clear()
    }

    private func install(_ sets: [Data]) -> Bool {
        guard let sps = sets.first(where: { AnnexB.kind($0) == 7 }),
              let pps = sets.first(where: { AnnexB.kind($0) == 8 }) else { return false }
        let storage = [sps as NSData, pps as NSData]
        var pointers = storage.map { UnsafePointer<UInt8>($0.bytes.assumingMemoryBound(to: UInt8.self)) }
        var sizes = storage.map(\.length)
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: 2,
            parameterSetPointers: &pointers,
            parameterSetSizes: &sizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &description
        )
        guard status == noErr, let description else { return false }
        return openSession(description)
    }

    private func openSession(_ description: CMVideoFormatDescription) -> Bool {
        state.lock()
        let previous = session
        session = nil
        let token = generation
        state.unlock()
        if let previous {
            VTDecompressionSessionWaitForAsynchronousFrames(previous)
            VTDecompressionSessionInvalidate(previous)
        }
        releaseContext()
        let retained = Unmanaged.passRetained(CameraDecodeContext(decoder: self, token: token))
        context = retained
        var callback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { refcon, _, status, _, image, _, _ in
                guard let refcon else { return }
                let context = Unmanaged<CameraDecodeContext>.fromOpaque(refcon).takeUnretainedValue()
                context.decoder?.finish(status: status, image: image, token: context.token)
            },
            decompressionOutputRefCon: retained.toOpaque()
        )
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var created: VTDecompressionSession?
        let decoded = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: &callback,
            decompressionSessionOut: &created
        )
        guard decoded == noErr, let created else {
            releaseContext()
            return false
        }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        state.lock()
        let current = generation == token
        if current {
            format = description
            session = created
        }
        state.unlock()
        if !current {
            VTDecompressionSessionInvalidate(created)
            releaseContext()
            return false
        }
        return true
    }

    private func finish(status: OSStatus, image: CVImageBuffer?, token: UInt64) {
        state.lock()
        let current = accepting && generation == token
        state.unlock()
        guard current, status == noErr, let image else { return }
        frames.store(image)
        SystemCamera.publish(image)
    }

    private func releaseContext() {
        context?.release()
        context = nil
    }

    private static func sample(_ nals: [Data], format: CMVideoFormatDescription, timestampUs: UInt64) -> CMSampleBuffer? {
        var payload = Data()
        for nal in nals {
            var length = UInt32(nal.count).bigEndian
            payload.append(Data(bytes: &length, count: 4))
            payload.append(nal)
        }
        guard !payload.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: payload.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: payload.count,
            flags: 0,
            blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = payload.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: payload.count)
        }
        guard copied == noErr else { return nil }
        let seconds = Double(timestampUs) / 1_000_000
        let pts = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = payload.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sample
        ) == noErr else { return nil }
        return sample
    }
}

import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VideoToolbox

public enum WebScreenError: LocalizedError {
    case noScreenRecording
    case noDisplay
    case encoder(String)
    case source(String)
    case virtualDisplay(String)

    public var errorDescription: String? {
        switch self {
        case .noScreenRecording: String(localized: "Screen Recording permission is required.")
        case .noDisplay: String(localized: "This Mac has no display to capture.")
        case .encoder(let message), .source(let message), .virtualDisplay(let message): message
        }
    }

    /// The browser error code the page shows with its instruction.
    public var code: String {
        switch self {
        case .noScreenRecording: "no_screen_recording"
        default: "core"
        }
    }
}

/// How a requested browser quality maps to a capture size on the main display. The screen is always
/// the real display, scaled down to fit the requested box and never upscaled past its native pixels.
public enum WebScreenPlan {
    public static func captureSize(displayWidth: Int, displayHeight: Int, requestedWidth: Int, requestedHeight: Int) -> (width: Int, height: Int) {
        let fallback = (width: max(2, requestedWidth & ~1), height: max(2, requestedHeight & ~1))
        guard displayWidth >= 2, displayHeight >= 2, requestedWidth >= 2, requestedHeight >= 2 else {
            return fallback
        }
        let evenDisplayWidth = displayWidth & ~1
        let evenDisplayHeight = displayHeight & ~1
        let scale = min(1, Double(requestedWidth) / Double(evenDisplayWidth), Double(requestedHeight) / Double(evenDisplayHeight))
        let width = max(2, Int((Double(evenDisplayWidth) * scale).rounded()) & ~1)
        let height = max(2, Int((Double(evenDisplayHeight) * scale).rounded()) & ~1)
        return (width, height)
    }
}

/// Where the screen pictures come from. The production source is Screen Capture Kit; tests use a fake.
public protocol WebFrameSource: AnyObject {
    var onFailure: ((String) -> Void)? { get set }
    func start(width: Int, height: Int, fps: Int, displayID: UInt32, emit: @escaping (CVPixelBuffer) -> Void) async throws
    func stop()
}

/// Captures one display with Screen Capture Kit at the encoder's size and frame rate.
public final class ScreenCaptureSource: NSObject, WebFrameSource, SCStreamOutput, SCStreamDelegate {
    public var onFailure: ((String) -> Void)?
    private var stream: SCStream?
    private var emit: ((CVPixelBuffer) -> Void)?
    private let queue = DispatchQueue(label: "nexus.web.screen.capture")

    public override init() {
        super.init()
    }

    public func start(width: Int, height: Int, fps: Int, displayID: UInt32, emit: @escaping (CVPixelBuffer) -> Void) async throws {
        stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let requested = displayID == 0 ? CGMainDisplayID() : displayID
        guard let display = content.displays.first(where: { $0.displayID == requested })
            ?? (displayID == 0 ? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first : nil) else {
            throw WebScreenError.noDisplay
        }
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(fps, 1)))
        configuration.queueDepth = 2
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.itur_709
        configuration.showsCursor = true
        configuration.streamName = "Nexus Web"
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        self.emit = emit
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        try await stream.startCapture()
        if self.stream !== stream { try? await stream.stopCapture() }
    }

    public func stop() {
        let stream = self.stream
        self.stream = nil
        emit = nil
        stream?.stopCapture { _ in }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, stream === self.stream else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? NSNumber,
              let status = SCFrameStatus(rawValue: raw.intValue) else {
            if let image = sampleBuffer.imageBuffer { emit?(image) }
            return
        }
        guard status == .complete || status == .idle, let image = sampleBuffer.imageBuffer else { return }
        emit?(image)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard stream === self.stream else { return }
        self.stream = nil
        onFailure?(error.localizedDescription)
    }
}

/// VideoToolbox H.264 low-latency encoder that hands out Annex-B access units with SPS/PPS in every keyframe.
public final class WebH264Encoder {
    public typealias Output = (Data, UInt64, Bool) -> Void
    private let width: Int
    private let height: Int
    private let fps: Int
    private let onFrame: Output
    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var forceKeyframe = true
    private var invalid = false

    public init(width: Int, height: Int, fps: Int, bitrate: Int, onFrame: @escaping Output) throws {
        self.width = max(2, width & ~1)
        self.height = max(2, height & ~1)
        self.fps = max(1, fps)
        self.onFrame = onFrame
        let spec = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue,
        ] as CFDictionary
        let attributes = [
            kCVPixelBufferPixelFormatTypeKey: NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferWidthKey: NSNumber(value: self.width),
            kCVPixelBufferHeightKey: NSNumber(value: self.height),
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        var created: VTCompressionSession?
        var status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(self.width),
            height: Int32(self.height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec,
            imageBufferAttributes: attributes,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        if status != noErr || created == nil {
            created = nil
            status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: Int32(self.width),
                height: Int32(self.height),
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: nil,
                imageBufferAttributes: attributes,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &created
            )
        }
        guard status == noErr, let session = created else {
            throw WebScreenError.encoder(String(localized: "The H.264 encoder could not start."))
        }
        self.session = session
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowOpenGOP, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: self.fps))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: self.fps * 2))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: max(bitrate, 200_000)))
        let window = 1.0 / Double(self.fps)
        let bytes = max(Int((Double(max(bitrate, 200_000)) / 8.0) * window), 1)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [NSNumber(value: bytes), NSNumber(value: window)] as CFArray)
        VTCompressionSessionPrepareToEncodeFrames(session)
        pool = VTCompressionSessionGetPixelBufferPool(session)
        var createdTransfer: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &createdTransfer) == noErr {
            transfer = createdTransfer
        } else {
            transfer = nil
        }
    }

    public func requestKeyframe() {
        lock.lock()
        forceKeyframe = true
        lock.unlock()
    }

    public func encode(_ image: CVPixelBuffer, timestampUs: UInt64, forceKeyframe force: Bool = false) {
        lock.lock()
        let session = self.session
        let invalid = self.invalid
        let lockForce = forceKeyframe || force
        forceKeyframe = false
        lock.unlock()
        guard let session, !invalid else { return }
        let source = prepared(image)
        let pts = CMTime(value: Int64(clamping: timestampUs), timescale: 1_000_000)
        let properties: CFDictionary? = lockForce ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
        var flags = VTEncodeInfoFlags()
        VTCompressionSessionEncodeFrame(session, imageBuffer: source, presentationTimeStamp: pts, duration: CMTime(value: 1, timescale: CMTimeScale(fps)), frameProperties: properties, infoFlagsOut: &flags) { [weak self] status, _, sample in
            guard let self else { return }
            if status == noErr, let sample {
                self.finish(sample)
            } else {
                self.onFailure?("The H.264 encoder failed.")
            }
        }
    }

    public var onFailure: ((String) -> Void)?

    private func prepared(_ image: CVPixelBuffer) -> CVPixelBuffer {
        let sourceWidth = CVPixelBufferGetWidth(image)
        let sourceHeight = CVPixelBufferGetHeight(image)
        let format = CVPixelBufferGetPixelFormatType(image)
        if sourceWidth == width, sourceHeight == height, format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
            return image
        }
        lock.lock()
        let pool = self.pool
        let transfer = self.transfer
        lock.unlock()
        guard let pool, let transfer else { return image }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &destination) == kCVReturnSuccess, let destination else { return image }
        guard VTPixelTransferSessionTransferImage(transfer, from: image, to: destination) == noErr else { return image }
        return destination
    }

    private func finish(_ sample: CMSampleBuffer) {
        lock.lock()
        let invalid = self.invalid
        lock.unlock()
        guard !invalid else { return }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return }
        var bytes = Data(count: length)
        let copied = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
        }
        guard copied == kCMBlockBufferNoErr else { return }
        let keyframe = sample.isSync || Self.hasIDR(bytes, lengthSize: Self.nalLength(sample.formatDescription))
        let sets = keyframe ? Self.parameterSets(sample.formatDescription) : []
        var annex = Data()
        let start = Data([0, 0, 0, 1])
        for set in sets {
            annex.append(start)
            annex.append(set)
        }
        annex.append(Self.annex(avcc: bytes, lengthSize: Self.nalLength(sample.formatDescription)))
        guard !annex.isEmpty else { return }
        let presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(sample)
        let stamp = presentationTimeStamp.isValid && presentationTimeStamp.seconds >= 0
            ? UInt64((presentationTimeStamp.seconds * 1_000_000).rounded())
            : UInt64((Date().timeIntervalSince1970 * 1_000_000).rounded())
        onFrame(annex, stamp, keyframe)
    }

    private static func nalLength(_ format: CMFormatDescription?) -> Int {
        guard let format else { return 4 }
        var count = 0
        var length: Int32 = 4
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length) == noErr, length > 0 else { return 4 }
        return Int(length)
    }

    private static func parameterSets(_ format: CMFormatDescription?) -> [Data] {
        guard let format else { return [] }
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil) == noErr else { return [] }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { continue }
            sets.append(Data(bytes: pointer, count: size))
        }
        return sets
    }

    private static func annex(avcc: Data, lengthSize: Int) -> Data {
        let bytes = [UInt8](avcc)
        let size = min(max(lengthSize, 1), 4)
        var out = Data()
        let start: [UInt8] = [0, 0, 0, 1]
        var offset = 0
        while offset + size <= bytes.count {
            var length = 0
            for index in 0..<size {
                length = (length << 8) | Int(bytes[offset + index])
            }
            offset += size
            if length <= 0 || offset + length > bytes.count { break }
            out.append(contentsOf: start)
            out.append(contentsOf: bytes[offset..<(offset + length)])
            offset += length
        }
        return out
    }

    private static func hasIDR(_ avcc: Data, lengthSize: Int) -> Bool {
        let bytes = [UInt8](avcc)
        let size = min(max(lengthSize, 1), 4)
        var offset = 0
        while offset + size <= bytes.count {
            var length = 0
            for index in 0..<size { length = (length << 8) | Int(bytes[offset + index]) }
            offset += size
            if length <= 0 || offset + length > bytes.count { break }
            if bytes[offset] & 0x1f == 5 { return true }
            offset += length
        }
        return false
    }

    public func invalidate() {
        lock.lock()
        invalid = true
        let session = self.session
        self.session = nil
        let transfer = self.transfer
        self.transfer = nil
        lock.unlock()
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        pool = nil
    }

    deinit {
        invalidate()
    }
}

private extension CMSampleBuffer {
    var isSync: Bool {
        if attachmentFlag(kCMSampleAttachmentKey_NotSync) == true { return false }
        if attachmentFlag(kCMSampleAttachmentKey_DependsOnOthers) == true { return false }
        return true
    }

    func attachmentFlag(_ key: CFString) -> Bool? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false), CFArrayGetCount(attachments) > 0 else { return nil }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
        guard let raw = CFDictionaryGetValue(dictionary, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
        return CFBooleanGetValue(unsafeBitCast(raw, to: CFBoolean.self))
    }
}

/// Owns the capture source and H.264 encoder for one browser screen stream.
public final class WebScreenStream {
    public typealias FrameHandler = (_ data: Data, _ timestampUs: UInt64, _ keyframe: Bool, _ width: UInt16, _ height: UInt16, _ fps: UInt16) -> Void
    private let onFrame: FrameHandler
    private let makeSource: () -> WebFrameSource
    private let lock = NSLock()
    private var source: WebFrameSource?
    private var encoder: WebH264Encoder?
    private var configured: (width: Int, height: Int, fps: Int, display: UInt32)?
    private var running = false
    public var onFailure: ((WebScreenError) -> Void)?

    public init(onFrame: @escaping FrameHandler, source: WebFrameSource? = nil) {
        self.onFrame = onFrame
        self.makeSource = { source ?? ScreenCaptureSource() }
    }

    public func start(width: Int, height: Int, fps: Int, displayID: UInt32) async throws {
        stop()
        let width = max(640, width & ~1)
        let height = max(360, height & ~1)
        let fps = max(1, fps)
        let bitrate = max(1_500_000, Int(Double(width) * Double(height) * Double(fps) * 0.064))
        let stream = self
        var encoder: WebH264Encoder!
        encoder = try WebH264Encoder(width: width, height: height, fps: fps, bitrate: bitrate) { data, timestamp, keyframe in
            stream.onFrame(data, timestamp, keyframe, UInt16(clamping: width), UInt16(clamping: height), UInt16(clamping: fps))
        }
        encoder.onFailure = { [weak self] message in self?.onFailure?(.encoder(message)) }
        let source = makeSource()
        source.onFailure = { [weak self] message in self?.onFailure?(.source(message)) }
        locked {
            self.encoder = encoder
            self.source = source
            configured = (width, height, fps, displayID)
            running = true
        }
        do {
            try await source.start(width: width, height: height, fps: fps, displayID: displayID) { [weak self] buffer in
                self?.encode(buffer)
            }
        } catch {
            locked {
                self.encoder = nil
                self.source = nil
                running = false
            }
            encoder.invalidate()
            source.stop()
            throw error
        }
    }

    public func update(width: Int, height: Int, fps: Int, displayID: UInt32) async throws {
        try await start(width: width, height: height, fps: fps, displayID: displayID)
    }

    private func encode(_ buffer: CVPixelBuffer) {
        lock.lock()
        let encoder = self.encoder
        let active = running
        lock.unlock()
        guard active, let encoder else { return }
        let timestamp = UInt64((Date().timeIntervalSince1970 * 1_000_000).rounded())
        encoder.encode(buffer, timestampUs: timestamp)
    }

    public func requestKeyframe() {
        lock.lock()
        let encoder = self.encoder
        lock.unlock()
        encoder?.requestKeyframe()
    }

    public func stop() {
        lock.lock()
        let source = self.source
        let encoder = self.encoder
        self.source = nil
        self.encoder = nil
        running = false
        configured = nil
        lock.unlock()
        source?.stop()
        encoder?.invalidate()
    }

    public var isRunning: Bool {
        locked { running }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    deinit {
        stop()
    }
}

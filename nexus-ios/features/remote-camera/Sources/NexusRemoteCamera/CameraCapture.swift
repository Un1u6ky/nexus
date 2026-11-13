import AVFoundation
import CoreMedia
import UIKit
import VideoToolbox

/// Front camera encoded as H.264 without B-frames.
final class RemoteCameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    typealias Send = (UInt16, UInt64, Data) -> Void
    typealias Ready = (UInt16, UInt16, UInt16) -> Void

    private let session = AVCaptureSession()
    private let control = DispatchQueue(label: "nexus.camera.control")
    private let samples = DispatchQueue(label: "nexus.camera.samples")
    private let state = NSLock()
    private var generation = 0
    private var compression: VTCompressionSession?
    private var tier: Tier = .high
    private var clockStart: CMTime?
    private var send: Send?
    private var ready: Ready?
    private var readySent = false
    private var videoSize = CMVideoDimensions(width: 0, height: 0)
    private var videoFps: Int32 = 30
    private var frameIndex = 0
    private var keyframeWanted = false
    /// Over TCP nothing is lost, so a keyframe is only needed at the start and after the core drops stale video.
    /// A keyframe every two seconds made a frame several times larger arrive that often and stall a slow link.
    private static let keyframeSeconds = 10
    private var camera: AVCaptureDevice?
    private var orientationWatch = 0

    private enum Tier {
        case high
        case low
    }

    func start(maxWidth: Int, maxHeight: Int, maxFps: Int, send: @escaping Send, ready: @escaping Ready, failed: @escaping (String) -> Void) {
        state.lock()
        generation += 1
        let token = generation
        state.unlock()
        Task {
            let videoOK = await Self.allowed(.video)
            self.control.async {
                self.state.lock()
                let current = self.generation == token
                self.state.unlock()
                guard current else { return }
                guard videoOK else {
                    DispatchQueue.main.async {
                        failed(String(localized: "Camera access was denied."))
                    }
                    return
                }
                self.send = send
                self.ready = ready
                do {
                    try self.configure(maxWidth: maxWidth, maxHeight: maxHeight, maxFps: maxFps)
                    self.session.startRunning()
                } catch {
                    self.tearDownLocked()
                    DispatchQueue.main.async {
                        failed(String(localized: "The camera could not start."))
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

    private func configure(maxWidth: Int, maxHeight: Int, maxFps: Int) throws {
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        defer { session.commitConfiguration() }
        guard let device = Self.frontCamera() else {
            throw CameraError.unavailable
        }
        camera = device
        let chosen = Self.choose(device: device, maxWidth: maxWidth, maxHeight: maxHeight, maxFps: maxFps)
        tier = chosen.tier
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CameraError.unavailable }
        session.addInput(input)
        try device.lockForConfiguration()
        device.activeFormat = chosen.format
        let duration = CMTime(value: 1, timescale: CMTimeScale(chosen.fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
        videoSize = chosen.dimensions
        videoFps = Int32(chosen.fps)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: samples)
        guard session.canAddOutput(output) else { throw CameraError.unavailable }
        session.addOutput(output)
        if let connection = output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if device.position == .front, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
        watchOrientation()
    }

    /// Portrait keeps the original upright picture. Landscape turns that picture with the phone.
    private func applyOrientation(_ orientation: UIDeviceOrientation, to connection: AVCaptureConnection) {
        guard let angle = Self.rotationAngle(orientation) else { return }
        guard connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle else { return }
        connection.videoRotationAngle = angle
    }

    private static func rotationAngle(_ orientation: UIDeviceOrientation) -> CGFloat? {
        switch orientation {
        case .portrait, .portraitUpsideDown:
            return 90
        case .landscapeLeft:
            return 180
        case .landscapeRight:
            return 0
        default:
            return nil
        }
    }

    private func watchOrientation() {
        orientationWatch += 1
        let token = orientationWatch
        DispatchQueue.main.async { [weak self] in
            guard let self, self.orientationWatch == token else { return }
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            NotificationCenter.default.addObserver(self, selector: #selector(self.turnWithPhone), name: UIDevice.orientationDidChangeNotification, object: nil)
            // UIKit is read here, on the main thread; the camera is changed on its own queue.
            let orientation = UIDevice.current.orientation
            self.control.async {
                guard self.orientationWatch == token, let connection = self.session.outputs.first?.connection(with: .video) else { return }
                self.applyOrientation(orientation, to: connection)
            }
        }
    }

    private func ignoreOrientation() {
        orientationWatch += 1
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
    }

    @objc private func turnWithPhone() {
        DispatchQueue.main.async { [weak self] in
            let orientation = UIDevice.current.orientation
            self?.control.async {
                guard let self, let connection = self.session.outputs.first?.connection(with: .video) else { return }
                self.applyOrientation(orientation, to: connection)
            }
        }
    }

    private func tearDownLocked() {
        ignoreOrientation()
        if session.isRunning {
            session.stopRunning()
        }
        state.lock()
        let encoder = compression
        compression = nil
        state.unlock()
        if let encoder {
            VTCompressionSessionInvalidate(encoder)
        }
        send = nil
        ready = nil
        readySent = false
        clockStart = nil
        frameIndex = 0
    }

    /// iOS can take the hardware encoder away while the app is in the background, for example under Notification
    /// Center. Drop it, so the next frame builds a new one and starts with a keyframe.
    func restartEncoder() {
        state.lock()
        let encoder = compression
        compression = nil
        state.unlock()
        if let encoder {
            VTCompressionSessionInvalidate(encoder)
        }
    }

    /// The next frame is encoded as a keyframe so the picture starts again after the core dropped stale video.
    func requestKeyframe() {
        state.lock()
        keyframeWanted = true
        state.unlock()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        encode(sampleBuffer)
    }

    private func encode(_ sample: CMSampleBuffer) {
        guard let pixel = CMSampleBufferGetImageBuffer(sample) else { return }
        let width = CVPixelBufferGetWidth(pixel)
        let height = CVPixelBufferGetHeight(pixel)
        state.lock()
        let token = generation
        var encoder = compression
        state.unlock()
        var fresh = false
        if encoder == nil || videoSize.width != Int32(width) || videoSize.height != Int32(height) {
            videoSize = CMVideoDimensions(width: Int32(width), height: Int32(height))
            guard let created = Self.makeEncoder(width: width, height: height, fps: videoFps) else {
                if tier == .high {
                    control.async { self.fallBack() }
                }
                return
            }
            state.lock()
            guard generation == token else {
                state.unlock()
                VTCompressionSessionInvalidate(created)
                return
            }
            compression = created
            state.unlock()
            // A turned phone gives frames of another size. The encoder for the old size is closed, not left behind.
            if let old = encoder {
                VTCompressionSessionInvalidate(old)
            }
            encoder = created
            fresh = true
            emitReady()
        }
        guard let encoder else { return }
        frameIndex += 1
        state.lock()
        let wanted = keyframeWanted
        keyframeWanted = false
        state.unlock()
        let force = fresh || wanted || frameIndex == 1 || frameIndex % max(Int(videoFps) * Self.keyframeSeconds, 1) == 0
        let props = force ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary : nil
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        var flags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: pixel, presentationTimeStamp: pts, duration: .invalid, frameProperties: props, infoFlagsOut: &flags) { [weak self] status, _, buffer in
            if status == kVTInvalidSessionErr {
                self?.restartEncoder()
                return
            }
            guard status == noErr, let self, let buffer else { return }
            self.state.lock()
            let live = self.generation == token
            self.state.unlock()
            guard live, let payload = Self.annexB(buffer) else { return }
            let keyframe = Self.keyframe(buffer)
            let when = self.timestamp(pts)
            self.send?(keyframe ? 1 : 0, when, payload)
        }
        if status == kVTInvalidSessionErr {
            // Taken away in the background, not too slow: build it again at the same quality.
            restartEncoder()
        } else if status != noErr, tier == .high {
            control.async { self.fallBack() }
        } else if status != noErr {
            restartEncoder()
        }
    }

    private func fallBack() {
        guard tier == .high else { return }
        tier = .low
        state.lock()
        let encoder = compression
        compression = nil
        state.unlock()
        if let encoder {
            VTCompressionSessionInvalidate(encoder)
        }
        guard let device = camera,
              let chosen = Self.pick(device: device, width: 1280, height: 720, fps: 30) else { return }
        session.beginConfiguration()
        do {
            try device.lockForConfiguration()
            device.activeFormat = chosen
            let duration = CMTime(value: 1, timescale: 30)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
            videoFps = 30
            videoSize = CMVideoFormatDescriptionGetDimensions(chosen.formatDescription)
        } catch {
            session.commitConfiguration()
            return
        }
        session.commitConfiguration()
        frameIndex = 0
    }

    private func timestamp(_ pts: CMTime) -> UInt64 {
        if clockStart == nil { clockStart = pts }
        guard let clockStart else { return 0 }
        return Self.micros(CMTimeSubtract(pts, clockStart))
    }

    private static func micros(_ time: CMTime) -> UInt64 {
        let seconds = CMTimeGetSeconds(time)
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return UInt64(seconds * 1_000_000)
    }

    private static func choose(device: AVCaptureDevice, maxWidth: Int, maxHeight: Int, maxFps: Int) -> (format: AVCaptureDevice.Format, fps: Int, dimensions: CMVideoDimensions, tier: Tier) {
        let width = min(1920, max(1, maxWidth))
        let height = min(1080, max(1, maxHeight))
        let fps = min(60, max(1, maxFps))
        if width >= 1920, height >= 1080, fps >= 60, let format = pick(device: device, width: 1920, height: 1080, fps: 60) {
            return (format, 60, CMVideoFormatDescriptionGetDimensions(format.formatDescription), .high)
        }
        if let format = pick(device: device, width: min(1280, width), height: min(720, height), fps: Double(min(30, fps)))
            ?? pick(device: device, width: 1280, height: 720, fps: 30) {
            return (format, min(30, fps), CMVideoFormatDescriptionGetDimensions(format.formatDescription), .low)
        }
        let format = device.activeFormat
        let range = format.videoSupportedFrameRateRanges.first
        let active = Int(range?.maxFrameRate ?? 30)
        return (format, min(active, fps), CMVideoFormatDescriptionGetDimensions(format.formatDescription), .low)
    }

    /// Of the formats with this size and frame rate, takes the one that offers the most
    /// Control Center video effects. The frame rate is never lowered to get them.
    private static func pick(device: AVCaptureDevice, width: Int, height: Int, fps: Double) -> AVCaptureDevice.Format? {
        let matching = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let size = (Int(dims.width) == width && Int(dims.height) == height) || (Int(dims.width) == height && Int(dims.height) == width)
            let rate = format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate + 0.1 >= fps && $0.minFrameRate - 0.1 <= fps }
            return size && rate
        }
        var best: AVCaptureDevice.Format?
        var bestScore = -1
        for format in matching {
            let score = effects(format)
            if score > bestScore {
                best = format
                bestScore = score
            }
        }
        return best
    }

    private static func effects(_ format: AVCaptureDevice.Format) -> Int {
        var score = 0
        if format.isPortraitEffectSupported { score += 1 }
        if format.isStudioLightSupported { score += 1 }
        if format.reactionEffectsSupported { score += 1 }
        if format.isCenterStageSupported { score += 1 }
        if #available(iOS 26.2, *), format.isEdgeLightSupported { score += 1 }
        return score
    }

    private static func frontCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private static func makeEncoder(width: Int, height: Int, fps: Int32) -> VTCompressionSession? {
        createEncoder(width: width, height: height, fps: fps, specification: nil)
    }

    private static func createEncoder(width: Int, height: Int, fps: Int32, specification: CFDictionary?) -> VTCompressionSession? {
        var session: VTCompressionSession?
        let attributes = [
            kCVPixelBufferPixelFormatTypeKey: NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification,
            imageBufferAttributes: attributes,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { return nil }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: max(Int(fps) * keyframeSeconds, 1)))
        let fullHD = max(width, height) >= 1920
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: fullHD ? 8_000_000 : 3_000_000))
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private static func keyframe(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
              let raw = attachments.first?[kCMSampleAttachmentKey_NotSync] else { return true }
        return (raw as? Bool) != true
    }

    private static func annexB(_ sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let total = CMBlockBufferGetDataLength(block)
        guard total > 0 else { return nil }
        var bytes = Data(count: total)
        let copied = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: base)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        let raw = [UInt8](bytes)
        var nalLength = 4
        if let format = CMSampleBufferGetFormatDescription(sample) {
            var headerLength: Int32 = 4
            if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &headerLength) == noErr,
               headerLength == 1 || headerLength == 2 || headerLength == 4 {
                nalLength = Int(headerLength)
            }
        }
        var payload = Data()
        if keyframe(sample), let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for index in 0..<count {
                var set: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &set, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                      let set else { continue }
                payload.append(contentsOf: [0, 0, 0, 1])
                payload.append(set, count: size)
            }
        }
        var offset = 0
        while offset + nalLength <= raw.count {
            var length = 0
            for index in 0..<nalLength {
                length = (length << 8) | Int(raw[offset + index])
            }
            offset += nalLength
            guard length > 0, offset + length <= raw.count else { break }
            payload.append(contentsOf: [0, 0, 0, 1])
            payload.append(contentsOf: raw[offset..<(offset + length)])
            offset += length
        }
        return payload.isEmpty ? nil : payload
    }

    private func emitReady() {
        guard !readySent, let ready else { return }
        readySent = true
        let width = UInt16(clamping: videoSize.width)
        let height = UInt16(clamping: videoSize.height)
        let fps = UInt16(clamping: videoFps)
        DispatchQueue.main.async {
            ready(width, height, fps)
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

private enum CameraError: Error {
    case unavailable
}

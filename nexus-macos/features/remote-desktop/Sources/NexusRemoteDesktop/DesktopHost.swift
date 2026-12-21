import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VideoToolbox

final class DesktopHost: NSObject, SCStreamOutput, SCStreamDelegate {
    let socket: DesktopSocket
    var onHello: ((String) -> Void)?
    /// Set for a virtual display host. Called with the viewer's screen in pixels and the frame rate,
    /// returns the new monitor. Capture starts only after it returns.
    var displayProvider: ((Int, Int, Int) async throws -> UInt32)?
    /// The viewer that used the virtual monitor left. The monitor can go.
    var onViewerLeft: (() -> Void)?
    var onDisplayFailed: ((String) -> Void)?
    var onAccepted: ((String) -> Void)?
    /// This computer's id, sent back to a viewer that probes the port.
    var localID: UUID?
    /// The rotating id sent back to a probe instead of `localID`, and the way back from a probe's
    /// rotating id to a trusted viewer.
    var presence: (() -> UUID?)?
    var resolve: ((UUID) -> UUID)?
    private var pendingSize: (width: Int, height: Int)?
    private var preparing = false
    private let lock = NSLock()
    private var destination: sockaddr_in?
    private var pending: sockaddr_in?
    private var pendingID: UUID?
    private var pendingKey: Data?
    private var pendingSession: UInt32 = 0
    /// Hellos the host answered with a challenge, by viewer address. Nothing else changes until one is answered.
    private var challenges: [String: DesktopChallenge] = [:]
    /// The trusted device that holds the screen, and when it was last heard.
    private var viewerID: UUID?
    private var lastViewer = Date.distantPast
    private var pendingName = "A Mac"
    private var prompted: sockaddr_in?
    var allowed = DesktopAllow()
    /// Seconds without a packet from the viewer before the host lets it go.
    var viewerTimeout: TimeInterval = 10
    private var sessionID: UInt32 = 0
    private var frameID: UInt32 = 0
    private var forceKeyframe = true
    private var lastViewerKeyframe = Date.distantPast
    private var compression: VTCompressionSession?
    private var transfer: VTPixelTransferSession?
    private var pixelPool: CVPixelBufferPool?
    private var stream: SCStream?
    private var running = false
    private var receiveThread: Thread?
    private var captureWidth = 0
    private var captureHeight = 0
    var displayID: UInt32 = 0
    var outputWidth = 0
    var outputHeight = 0
    private var latestImage: CVPixelBuffer?
    private var pendingEncode = false
    private var frameClock: Int64 = 0
    private var inFlight = 0
    private var seenFrame: UInt64 = 0
    private var queuedFrame: UInt64 = 0
    private var lastPicture: TimeInterval = 0
    private var paceArmed = false
    private var lastMouse: UInt32 = 0
    private var appliedInput = InputWindow()
    private var knownPeers: [DesktopPeer] = []
    /// Trusted mobile devices may join a new virtual monitor without a screen-sharing prompt.
    private var trustedPhones: Set<UUID> = []
    private var trustedTablets: Set<UUID> = []
    private var localPublic: Data?
    private var sessionKey: Data?
    /// The core's key for one session with a trusted device and a context, or nil when it is not trusted.
    private var agree: ((UUID, Data) -> Data?)?
    private var keyFlags = CGEventFlags()
    private var framesPerSecond: Int32 = 60
    private var capturePaused = false
    private let encodeQueue = DispatchQueue(label: "nexus-desktop-encode")
    private let sendQueue = DispatchQueue(label: "nexus-desktop-send")

    init(socket: DesktopSocket) {
        self.socket = socket
    }

    func setIdentity(publicKey: Data?, agree: ((UUID, Data) -> Data?)?) {
        lock.lock()
        localPublic = publicKey?.count == 65 ? publicKey : nil
        self.agree = agree
        lock.unlock()
    }

    func setPeers(_ peers: [DesktopPeer]) {
        lock.lock()
        knownPeers = peers
        lock.unlock()
    }

    func setPhones(_ ids: Set<UUID>, tablets: Set<UUID>) {
        lock.lock()
        trustedPhones = ids
        trustedTablets = tablets.intersection(ids)
        lock.unlock()
    }

    func setFrameRate(_ rate: Int) {
        let next: Int32 = rate >= 120 ? 120 : 60
        lock.lock()
        framesPerSecond = next
        let session = compression
        let active = stream
        let width = captureWidth
        let height = captureHeight
        lock.unlock()
        if let session {
            applyRateControl(session, framesPerSecond: next)
        }
        guard let active, width > 0, height > 0 else { return }
        let configuration = captureConfiguration(width: width, height: height, framesPerSecond: next)
        Task { try? await active.updateConfiguration(configuration) }
    }

    func start() async throws -> UInt16 {
        let port = try socket.bind(port: DesktopTarget.port)
        running = true
        let thread = Thread { [weak self] in
            while let self, self.running {
                if let (packet, address) = self.socket.receive() {
                    self.receive(packet, from: address)
                }
                self.dropSilentViewer()
            }
        }
        thread.name = "nexus-desktop-host"
        thread.start()
        receiveThread = thread
        if displayProvider == nil {
            try await startCapture()
        } else if sessionID == 0 {
            sessionID = UInt32.random(in: 1...UInt32.max)
        }
        return port
    }

    func stop() {
        running = false
        lock.lock()
        let ending = destination ?? pending
        let session = sessionID
        destination = nil
        viewerID = nil
        sessionKey = nil
        pending = nil
        pendingID = nil
        pendingKey = nil
        challenges.removeAll()
        prompted = nil
        paceArmed = false
        lock.unlock()
        if let ending {
            socket.send(DesktopPacket(kind: .reject, session: session), to: ending)
        }
        stream?.stopCapture { _ in }
        stream = nil
        if let compression {
            VTCompressionSessionInvalidate(compression)
        }
        compression = nil
        if let transfer {
            VTPixelTransferSessionInvalidate(transfer)
        }
        transfer = nil
        pixelPool = nil
        usleep(50_000)
        sendQueue.sync {}
        socket.close()
    }

    func allow() {
        guard let provider = displayProvider else {
            completeAllow()
            return
        }
        lock.lock()
        guard !preparing, let address = pending, let size = pendingSize else {
            lock.unlock()
            return
        }
        preparing = true
        let rate = Int(framesPerSecond)
        let same = stream != nil && captureWidth == size.width && captureHeight == size.height
        lock.unlock()
        Task { [weak self] in
            guard let self else { return }
            do {
                if !same {
                    self.stopCapture()
                    let id = try await provider(size.width, size.height, rate)
                    self.displayID = id
                    self.outputWidth = size.width
                    self.outputHeight = size.height
                    try await self.startCapture()
                }
                self.endPreparing()
                self.completeAllow()
            } catch {
                let session = self.failPreparing()
                self.socket.send(DesktopPacket(kind: .reject, session: session), to: address)
                let text = error.localizedDescription
                DispatchQueue.main.async { [weak self] in self?.onDisplayFailed?(text) }
            }
        }
    }

    private func endPreparing() {
        lock.lock()
        preparing = false
        lock.unlock()
    }

    private func failPreparing() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        preparing = false
        pending = nil
        pendingID = nil
        pendingKey = nil
        prompted = nil
        return pendingSession
    }

    private func stopCapture() {
        let active = stream
        stream = nil
        active?.stopCapture { _ in }
    }

    private func completeAllow() {
        lock.lock()
        guard let address = pending, let id = pendingID, let key = pendingKey, key.count == 32 else {
            lock.unlock()
            return
        }
        allowed.remember(id)
        let previous = destination.flatMap { Self.sameViewer($0, address) ? nil : $0 }
        let previousSession = sessionID
        destination = address
        viewerID = id
        sessionKey = key
        sessionID = pendingSession
        lastViewer = Date()
        lastMouse = 0
        appliedInput.reset()
        pending = nil
        pendingID = nil
        pendingKey = nil
        forceKeyframe = true
        pendingEncode = true
        let session = sessionID
        let name = pendingName
        lock.unlock()
        if let previous {
            socket.send(DesktopPacket(kind: .reject, session: previousSession), to: previous)
        }
        sendAccept(to: address, session: session, key: key)
        DispatchQueue.main.async { [weak self] in self?.onAccepted?(name) }
        scheduleEncode(becauseNewFrame: false)
    }

    private func sendAccept(to address: sockaddr_in, session: UInt32, key: Data) {
        let accept = DesktopPacket(kind: .accept, flags: DesktopPacket.naturalScrollFlag, session: session)
        socket.send(DesktopGuard.protect(accept, key: key), to: address)
    }

    /// The trusted list changed. A viewer that is no longer trusted loses the screen at once, and is forgotten.
    func keepTrusted(_ ids: Set<UUID>) {
        allowed.keep(ids)
        lock.lock()
        challenges = challenges.filter { ids.contains($0.value.device) }
        if let id = pendingID, !ids.contains(id) {
            pending = nil
            pendingID = nil
            pendingKey = nil
            prompted = nil
        }
        guard let id = viewerID, !ids.contains(id) else {
            lock.unlock()
            return
        }
        let ending = endViewer()
        lock.unlock()
        finish(ending)
    }

    /// A viewer that sent nothing for 10 seconds, not even its keepalive, is gone.
    func dropSilentViewer() {
        lock.lock()
        guard destination != nil, Date().timeIntervalSince(lastViewer) > viewerTimeout else {
            lock.unlock()
            return
        }
        let ending = endViewer()
        lock.unlock()
        finish(ending)
    }

    /// Call with the lock held. Returns where to send the closing reject.
    private func endViewer() -> (address: sockaddr_in, session: UInt32, virtual: Bool)? {
        guard let address = destination else { return nil }
        destination = nil
        viewerID = nil
        sessionKey = nil
        paceArmed = false
        return (address, sessionID, displayProvider != nil)
    }

    private func finish(_ ending: (address: sockaddr_in, session: UInt32, virtual: Bool)?) {
        guard let ending else { return }
        socket.send(DesktopPacket(kind: .reject, session: ending.session), to: ending.address)
        if ending.virtual {
            stopCapture()
            DispatchQueue.main.async { [weak self] in self?.onViewerLeft?() }
        }
    }

    func reject() {
        lock.lock()
        let address = pending
        let session = pendingSession
        pending = nil
        pendingID = nil
        pendingKey = nil
        prompted = nil
        lock.unlock()
        if let address {
            socket.send(DesktopPacket(kind: .reject, session: session), to: address)
        }
    }

    func promptClosed() {
        lock.lock()
        prompted = nil
        lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if captureIsPaused(sampleBuffer) {
            lock.lock()
            capturePaused = true
            lock.unlock()
            return
        }
        if let image = sampleBuffer.imageBuffer {
            lock.lock()
            if capturePaused {
                capturePaused = false
                forceKeyframe = true
                pendingEncode = true
            }
            latestImage = image
            seenFrame &+= 1
            lock.unlock()
            scheduleEncode(becauseNewFrame: true)
        } else {
            scheduleEncode(becauseNewFrame: false)
        }
    }

    private func encodeLatest(becauseNewFrame: Bool) {
        lock.lock()
        let pending = pendingEncode
        let newer = seenFrame != queuedFrame
        guard becauseNewFrame || pending || newer else {
            lock.unlock()
            return
        }
        let image = latestImage
        let generation = seenFrame
        let hasViewer = destination != nil
        let now = Date().timeIntervalSince1970
        let rate = max(framesPerSecond, 1)
        let interval = 1.0 / Double(rate)
        let elapsed = lastPicture == 0 ? interval : now - lastPicture
        // A new capture is not due by itself. Cursor motion can arrive faster than the
        // selected rate, and those frames are cheap enough to encode all of them.
        let due = pending || elapsed + 0.0005 >= interval
        let session = compression
        let room = inFlight < 2
        var force = false
        let ready = image != nil && hasViewer && session != nil && room && due && (newer || pending)
        if ready {
            inFlight += 1
            pendingEncode = false
            queuedFrame = generation
            lastPicture = now
            paceArmed = false
            force = forceKeyframe
            forceKeyframe = false
            frameClock += 1
        } else if image != nil && hasViewer && session != nil && room && !due && (newer || pending) && !paceArmed {
            paceArmed = true
            let wait = max(0, interval - elapsed)
            lock.unlock()
            encodeQueue.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.paceArmed = false
                self.lock.unlock()
                self.encodeLatest(becauseNewFrame: false)
            }
            return
        }
        let clock = frameClock - 1
        lock.unlock()
        let timescale = rate
        guard ready, let image, let session else { return }
        tagCapture(image)
        guard let frame = encoderFrame(image) else {
            finishEncode(success: false, restoreKeyframe: force)
            return
        }
        let properties: CFDictionary? = force
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil
        var flags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: frame,
            presentationTimeStamp: CMTime(value: clock, timescale: timescale),
            duration: CMTime(value: 1, timescale: timescale),
            frameProperties: properties,
            infoFlagsOut: &flags
        ) { [weak self] status, _, sample in
            guard let self else { return }
            if status == noErr, let sample {
                if let carried = self.carry(sample) {
                    self.finishEncode(success: true, restoreKeyframe: false)
                    self.sendQueue.async { [weak self] in
                        self?.deliver(carried)
                    }
                } else {
                    self.finishEncode(success: true, restoreKeyframe: false)
                }
            } else {
                self.finishEncode(success: false, restoreKeyframe: force)
            }
        }
        if status != noErr {
            finishEncode(success: false, restoreKeyframe: force)
        }
    }

    private func scheduleEncode(becauseNewFrame: Bool) {
        encodeQueue.async { [weak self] in
            self?.encodeLatest(becauseNewFrame: becauseNewFrame)
        }
    }

    private func finishEncode(success: Bool, restoreKeyframe: Bool) {
        lock.lock()
        if inFlight > 0 { inFlight -= 1 }
        var followUp = false
        if success {
            followUp = seenFrame != queuedFrame || pendingEncode
        } else {
            pendingEncode = true
            if restoreKeyframe { forceKeyframe = true }
            followUp = true
        }
        lock.unlock()
        if followUp {
            scheduleEncode(becauseNewFrame: false)
        }
    }

    private func captureIsPaused(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? NSNumber,
              let status = SCFrameStatus(rawValue: raw.intValue) else { return false }
        switch status {
        case .blank, .suspended, .stopped:
            return true
        default:
            return false
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard running, stream === self.stream else { return }
        lock.lock()
        forceKeyframe = true
        pendingEncode = true
        lock.unlock()
        self.stream = nil
        Task { [weak self] in
            guard let self, self.running else { return }
            try? await self.startCapture()
        }
    }

    private func captureConfiguration(width: Int, height: Int, framesPerSecond: Int32) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        // Do not change queueDepth. It stays at 2.
        configuration.queueDepth = 2
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.itur_709
        configuration.showsCursor = true
        configuration.streamName = "Nexus"
        return configuration
    }

    private func startCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let requested = displayID == 0 ? CGMainDisplayID() : displayID
        if displayProvider != nil, !content.displays.contains(where: { $0.displayID == requested }) {
            // Never fall back to a real screen for a virtual display.
            throw DesktopError.noDisplay
        }
        guard let display = content.displays.first(where: { $0.displayID == requested })
            ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
            ?? content.displays.first else {
            throw DesktopError.noDisplay
        }
        displayID = display.displayID
        let modes = (CGDisplayCopyAllDisplayModes(displayID, nil) as? [CGDisplayMode]) ?? []
        let native = modes.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        let pixelWidth = CGFloat(native?.pixelWidth ?? CGDisplayPixelsWide(displayID))
        let pixelHeight = CGFloat(native?.pixelHeight ?? CGDisplayPixelsHigh(displayID))
        var width: Int
        var height: Int
        if outputWidth >= 2, outputHeight >= 2 {
            width = outputWidth & ~1
            height = outputHeight & ~1
        } else {
            let scale = min(1, 3840 / max(pixelWidth, 1), 2160 / max(pixelHeight, 1))
            width = max(2, Int((pixelWidth * scale).rounded()) & ~1)
            height = max(2, Int((pixelHeight * scale).rounded()) & ~1)
        }
        captureWidth = width
        captureHeight = height
        let rate = framesPerSecond
        let configuration = captureConfiguration(width: width, height: height, framesPerSecond: rate)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        try openEncoder(width: width, height: height)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "nexus-desktop-capture"))
        try await stream.startCapture()
        self.stream = stream
        if sessionID == 0 {
            sessionID = UInt32.random(in: 1...UInt32.max)
        }
    }

    private func openEncoder(width: Int, height: Int) throws {
        var session: VTCompressionSession?
        let spec = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue,
        ] as CFDictionary
        let imageBufferAttributes = [
            kCVPixelBufferPixelFormatTypeKey: NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec,
            imageBufferAttributes: imageBufferAttributes,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { throw DesktopError.encoder(String(localized: "The hardware encoder could not start.")) }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        // A forced keyframe must be a closed IDR. With an open GOP VideoToolbox sends a CRA, and the
        // pictures after it still point at frames the viewer never got, which FFmpeg draws grey on Linux.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowOpenGOP, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        applyRateControl(session, framesPerSecond: framesPerSecond)
        VTCompressionSessionPrepareToEncodeFrames(session)
        let pool = VTCompressionSessionGetPixelBufferPool(session)
        var pixelTransfer: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &pixelTransfer) != noErr {
            pixelTransfer = nil
        }
        lock.lock()
        let retired = compression
        let retiredTransfer = transfer
        compression = session
        transfer = pixelTransfer
        pixelPool = pool
        lock.unlock()
        encodeQueue.async {
            if let retired {
                VTCompressionSessionInvalidate(retired)
            }
            if let retiredTransfer {
                VTPixelTransferSessionInvalidate(retiredTransfer)
            }
        }
    }

    private func applyRateControl(_ session: VTCompressionSession, framesPerSecond: Int32) {
        // 50 Mbit/s is the ceiling. Above that the link buffers and the cursor hitches.
        // Average plus a one-frame cap: a still screen stays small, and one frame cannot burst past the ceiling.
        let bitsPerSecond: Int32 = 50_000_000
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: framesPerSecond))
        // No periodic keyframe. VideoToolbox cannot spread one across later frames, so an IDR
        // is sent only when this session starts or the viewer asks. An hour is the backstop.
        let keyframeInterval = framesPerSecond * 60 * 60
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: keyframeInterval))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 60 * 60))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitsPerSecond))
        Self.setFrameLimit(session, framesPerSecond: framesPerSecond, bytes: Self.frameBudget(framesPerSecond))
    }

    private static func frameBudget(_ framesPerSecond: Int32) -> Int {
        let window = 1.0 / Double(max(framesPerSecond, 1))
        return max(Int(50_000_000.0 / 8.0 * window), 1)
    }

    private static func setFrameLimit(_ session: VTCompressionSession, framesPerSecond: Int32, bytes: Int) {
        let window = 1.0 / Double(max(framesPerSecond, 1))
        let limits = [NSNumber(value: max(bytes, 1)), NSNumber(value: window)] as CFArray
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
    }

    private func encoderFrame(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        lock.lock()
        let pool = pixelPool
        let session = transfer
        lock.unlock()
        guard let pool, let session else { return nil }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &destination) == kCVReturnSuccess, let destination else { return nil }
        guard VTPixelTransferSessionTransferImage(session, from: source, to: destination) == noErr else { return nil }
        return destination
    }

    private func tagCapture(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    private struct OutboundFrame {
        var sample: Data
        var sets: [Data]
        var lengthSize: Int
        var keyframe: Bool
    }

    private func carry(_ sample: CMSampleBuffer) -> OutboundFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let total = CMBlockBufferGetDataLength(block)
        guard total > 0 else { return nil }
        var bytes = Data(count: total)
        let copied = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: base)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        let sync = sample.isSync
        let sets = sync ? parameterSets(sample) : []
        return OutboundFrame(sample: bytes, sets: sets, lengthSize: nalLength(sample), keyframe: sync && !sets.isEmpty)
    }

    private func deliver(_ frame: OutboundFrame) {
        let payload = annexBitstream(sets: frame.sets, sample: frame.sample, lengthSize: frame.lengthSize)
        guard !payload.isEmpty else { return }
        lock.lock()
        let address = destination
        let session = sessionID
        let id = frameID
        frameID &+= 1
        let width = UInt16(clamping: captureWidth)
        let height = UInt16(clamping: captureHeight)
        let key = sessionKey
        lock.unlock()
        guard let address, let key, key.count == 32 else { return }
        let packets = DesktopPacket.protectedVideoPackets(session: session, frameID: id, timestamp: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000)), width: width, height: height, keyframe: frame.keyframe, payload: payload)
        for packet in packets {
            socket.send(DesktopGuard.protect(packet, key: key), to: address)
        }
    }

    private func nalLength(_ sample: CMSampleBuffer) -> Int {
        guard let format = sample.formatDescription else { return 4 }
        var count = 0
        var length: Int32 = 4
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length) == noErr, length > 0 else {
            return 4
        }
        return Int(length)
    }

    private func annexBitstream(sets: [Data], sample: Data, lengthSize: Int) -> Data {
        let start = Data([0x00, 0x00, 0x00, 0x01])
        var data = Data()
        data.reserveCapacity(sample.count + sets.reduce(0) { $0 + $1.count + 4 })
        for set in sets {
            data.append(start)
            data.append(set)
        }
        let bytes = [UInt8](sample)
        let size = min(max(lengthSize, 1), 4)
        var offset = 0
        while offset + size <= bytes.count {
            var length = 0
            for index in 0..<size {
                length = (length << 8) | Int(bytes[offset + index])
            }
            offset += size
            if length <= 0 || offset + length > bytes.count {
                break
            }
            data.append(start)
            data.append(contentsOf: bytes[offset..<(offset + length)])
            offset += length
        }
        return data
    }

    private func parameterSets(_ sample: CMSampleBuffer) -> [Data] {
        guard let format = sample.formatDescription else { return [] }
        var count = 0
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil) == noErr else {
            return []
        }
        var sets: [Data] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { continue }
            sets.append(Data(bytes: pointer, count: size))
        }
        return sets
    }

    /// The trusted device that holds the screen now.
    var currentViewer: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return viewerID
    }

    func receive(_ raw: DesktopPacket, from address: sockaddr_in) {
        switch raw.kind {
        case .hello:
            hello(raw, from: address)
            return
        case .answer:
            answer(raw, from: address)
            return
        case .probe:
            probe(raw, from: address)
            return
        case .reject:
            // The viewer closed. Only the viewer that holds the screen can end it, and only its own session.
            lock.lock()
            guard let current = destination, Self.sameViewer(current, address), raw.session == sessionID else {
                lock.unlock()
                return
            }
            let ending = endViewer()
            lock.unlock()
            if let ending, ending.virtual {
                stopCapture()
                DispatchQueue.main.async { [weak self] in self?.onViewerLeft?() }
            }
            return
        case .accept, .challenge, .present:
            return
        default:
            break
        }
        // Everything else is sealed with this session's key and comes from the viewer that holds the screen.
        lock.lock()
        let key = sessionKey
        let session = sessionID
        let current = destination
        lock.unlock()
        guard let current, Self.sameViewer(current, address), raw.session == session,
              let packet = DesktopGuard.reveal(raw, key: key) else { return }
        lock.lock()
        lastViewer = Date()
        lock.unlock()
        switch packet.kind {
        case .requestKeyframe:
            let now = Date()
            lock.lock()
            let accept = now.timeIntervalSince(lastViewerKeyframe) >= 1
            if accept {
                lastViewerKeyframe = now
                forceKeyframe = true
                pendingEncode = true
            }
            lock.unlock()
            if accept {
                scheduleEncode(becauseNewFrame: false)
            }
        case .mouseMove:
            guard newer(packet.frameID, than: lastMouse) else { return }
            lastMouse = packet.frameID
            move(packet)
        case .mouseButton, .key, .scroll:
            guard remember(packet.frameID) else { return }
            apply(packet)
        case .keepalive:
            // Answered, so a viewer whose key went out of step hears silence and says hello again.
            socket.send(DesktopGuard.protect(DesktopPacket(kind: .keepalive, session: session), key: key), to: address)
        default:
            break
        }
    }

    /// An open hello names a rotating id and a nonce. The core says whether it is a trusted device and gives the
    /// key for this session; the host only answers with its own nonce. A recorded hello sent again changes nothing.
    private func hello(_ packet: DesktopPacket, from address: sockaddr_in) {
        guard let hello = DesktopHandshake.readHello(packet.payload) else { return }
        let caller = resolve?(hello.id) ?? hello.id
        let hostNonce = DesktopHandshake.nonce()
        lock.lock()
        let currentAgree = agree
        lock.unlock()
        guard let key = currentAgree?(caller, DesktopHandshake.context(viewer: hello.nonce, host: hostNonce)), key.count == 32 else {
            socket.send(DesktopPacket(kind: .reject), to: address)
            return
        }
        var size: (width: Int, height: Int)?
        if displayProvider != nil {
            let width = Int(packet.width) & ~1
            let height = Int(packet.height) & ~1
            guard packet.flags & DesktopPacket.virtualDisplayFlag != 0, width >= 640, height >= 480 else {
                socket.send(DesktopPacket(kind: .reject), to: address)
                return
            }
            size = (width, height)
        }
        let session = UInt32.random(in: 1...UInt32.max)
        let now = Date()
        lock.lock()
        challenges = challenges.filter { now.timeIntervalSince($0.value.made) < 10 }
        if challenges.count >= 16, challenges[Self.slot(address)] == nil {
            lock.unlock()
            return
        }
        challenges[Self.slot(address)] = DesktopChallenge(device: caller, session: session, key: key, size: size, made: now)
        lock.unlock()
        socket.send(DesktopPacket(kind: .challenge, session: session, payload: hostNonce), to: address)
    }

    /// The viewer sealed its answer with the session key: it holds the trusted device's key. Only now does the
    /// host ask the person, switch the key, or move the picture to this address.
    private func answer(_ packet: DesktopPacket, from address: sockaddr_in) {
        let slot = Self.slot(address)
        lock.lock()
        guard let challenge = challenges[slot], challenge.session == packet.session,
              Date().timeIntervalSince(challenge.made) < 10 else {
            lock.unlock()
            return
        }
        lock.unlock()
        guard DesktopGuard.reveal(packet, key: challenge.key) != nil else { return }
        lock.lock()
        challenges[slot] = nil
        if let current = destination, Self.sameViewer(current, address), viewerID == challenge.device {
            // The same viewer again, for example after its accept was lost: it moves to the new key.
            sessionKey = challenge.key
            sessionID = challenge.session
            lastViewer = Date()
            lastMouse = 0
            appliedInput.reset()
            forceKeyframe = true
            pendingEncode = true
            lock.unlock()
            sendAccept(to: address, session: challenge.session, key: challenge.key)
            scheduleEncode(becauseNewFrame: false)
            return
        }
        let mobile = trustedPhones.contains(challenge.device)
        // A proven trusted tablet may join an already shared desktop. Ordinary phones only join virtual displays automatically.
        let known = DesktopTarget.admitsWithoutPrompt(known: allowed.known(challenge.device), mobile: mobile,
                                                      tablet: trustedTablets.contains(challenge.device), virtual: displayProvider != nil)
        if destination != nil, !known {
            lock.unlock()
            socket.send(DesktopPacket(kind: .reject, session: challenge.session), to: address)
            return
        }
        if let size = challenge.size {
            pendingSize = size
        }
        let repeatPrompt = prompted.map { Self.sameViewer($0, address) } ?? false
        pending = address
        pendingID = challenge.device
        pendingKey = challenge.key
        pendingSession = challenge.session
        let name = knownPeers.first { $0.id == challenge.device }?.name
            ?? knownPeers.first { $0.host == DesktopSocket.host(address) }?.name
            ?? "A Mac"
        pendingName = name
        if known {
            prompted = nil
            lock.unlock()
            allow()
        } else if !repeatPrompt {
            prompted = address
            lock.unlock()
            DispatchQueue.main.async { [weak self] in self?.onHello?(name) }
        } else {
            lock.unlock()
        }
    }

    /// A trusted viewer that could not see mDNS, over a mesh network, asks whether this computer shares.
    /// The probe carries the viewer's rotating id and no key: the core knows whether it is a trusted device.
    private func probe(_ packet: DesktopPacket, from address: sockaddr_in) {
        guard let id = localID, let seen = Self.callerID(packet.payload) else { return }
        let caller = resolve?(seen) ?? seen
        lock.lock()
        let currentAgree = agree
        lock.unlock()
        guard let check = currentAgree?(caller, Data("NXRD-PROBE".utf8)), check.count == 32 else { return }
        let mode = displayProvider != nil ? "display" : ""
        socket.send(DesktopPacket(kind: .present, payload: DesktopProbeMessage.reply(id: presence?() ?? id, mode: mode)), to: address)
    }

    private static func slot(_ address: sockaddr_in) -> String {
        "\(DesktopSocket.host(address)):\(UInt16(bigEndian: address.sin_port))"
    }

    private static func sameViewer(_ left: sockaddr_in, _ right: sockaddr_in) -> Bool {
        left.sin_addr.s_addr == right.sin_addr.s_addr && left.sin_port == right.sin_port
    }

    private static func callerID(_ payload: Data) -> UUID? {
        guard payload.count >= 36, let text = String(data: payload.prefix(36), encoding: .utf8) else { return nil }
        return UUID(uuidString: text)
    }

    private func remember(_ sequence: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return appliedInput.accept(sequence)
    }

    private func pointer(of packet: DesktopPacket) -> CGPoint {
        let bounds = CGDisplayBounds(displayID == 0 ? CGMainDisplayID() : displayID)
        return DesktopPointer.displayPosition(frameX: packet.width, frameY: packet.height, frameWidth: captureWidth, frameHeight: captureHeight, display: bounds)
    }

    private func move(_ packet: DesktopPacket) {
        DesktopControl.move(to: pointer(of: packet))
    }

    private func apply(_ packet: DesktopPacket) {
        let point = pointer(of: packet)
        switch packet.kind {
        case .mouseButton:
            let button = packet.payload.first ?? 0
            let down = packet.payload.dropFirst().first == 1
            DesktopControl.click(at: point, button: button, down: down)
        case .key:
            let bytes = [UInt8](packet.payload)
            guard bytes.count >= 3 else { return }
            let code = CGKeyCode(readU16(bytes, 0))
            let down = bytes[2] == 1
            if code == KeyModifiers.language {
                if down { DesktopControl.selectNextLanguage() }
                return
            }
            if bytes.count >= 4 {
                keyFlags = KeyModifiers.eventFlags(bytes[3])
            } else if let flag = modifierFlag(code) {
                if down { keyFlags.insert(flag) } else { keyFlags.remove(flag) }
            }
            DesktopControl.key(code: code, down: down, flags: keyFlags)
        case .scroll:
            let bytes = [UInt8](packet.payload)
            guard bytes.count >= 2 else { return }
            let delta = Int32(Int16(bitPattern: readU16(bytes, 0)))
            DesktopControl.scroll(delta: delta)
        default:
            break
        }
    }

    private func modifierFlag(_ code: CGKeyCode) -> CGEventFlags? {
        switch code {
        case 0x38, 0x3C: .maskShift
        case 0x3B, 0x3E: .maskControl
        case 0x3A, 0x3D: .maskAlternate
        case 0x36, 0x37: .maskCommand
        default: nil
        }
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

struct DesktopChallenge {
    let device: UUID
    let session: UInt32
    let key: Data
    let size: (width: Int, height: Int)?
    let made: Date
}

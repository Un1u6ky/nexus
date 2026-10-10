import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VideoToolbox

final class DesktopHost: NSObject, SCStreamOutput, SCStreamDelegate {
    let socket: DesktopSocket
    var onHello: ((String) -> Void)?
    private let lock = NSLock()
    private var destination: sockaddr_in?
    private var pending: sockaddr_in?
    private var pendingID: UUID?
    private var pendingName = "A Mac"
    private let allowed = DesktopAllow()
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
    private var latestImage: CVPixelBuffer?
    private var pendingEncode = false
    private var frameClock: Int64 = 0
    private var sendingPicture = false
    private var lastPicture: TimeInterval = 0
    private var lastMouse: UInt32 = 0
    private var appliedInput: Set<UInt32> = []
    private var knownPeers: [DesktopPeer] = []
    private var localPublic: Data?
    private var sessionKey: Data?
    private var agree: ((UUID, Data) -> Data?)?
    private var keyFlags = CGEventFlags()
    private var framesPerSecond: Int32 = 60
    private var capturePaused = false
    private var frameWaiting = false
    private let encodeQueue = DispatchQueue(label: "nexus-desktop-encode")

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
        let port = try socket.bind()
        running = true
        let thread = Thread { [weak self] in
            while let self, self.running {
                guard let (packet, address) = self.socket.receive() else { continue }
                self.receive(packet, from: address)
            }
        }
        thread.name = "nexus-desktop-host"
        thread.start()
        receiveThread = thread
        try await startCapture()
        return port
    }

    func stop() {
        running = false
        lock.lock()
        let ending = destination ?? pending
        let session = sessionID
        destination = nil
        pending = nil
        pendingID = nil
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
        socket.close()
    }

    func allow() {
        lock.lock()
        let address = pending
        let id = pendingID
        destination = pending
        pending = nil
        pendingID = nil
        forceKeyframe = true
        pendingEncode = true
        let session = sessionID
        let key = localPublic ?? Data()
        lock.unlock()
        if let address {
            allowed.remember(id, host: DesktopSocket.host(address))
            DesktopLog.write(role: "host", event: "accept", "key=0")
            socket.send(DesktopPacket(kind: .accept, flags: DesktopPacket.naturalScrollFlag, session: session, payload: key), to: address)
        }
        scheduleEncode(becauseNewFrame: false)
    }

    func reject() {
        lock.lock()
        let address = pending
        pending = nil
        pendingID = nil
        let session = sessionID
        lock.unlock()
        if let address {
            socket.send(DesktopPacket(kind: .reject, session: session), to: address)
        }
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
            if sendingPicture { frameWaiting = true }
            let viewing = destination != nil
            let captureKey = forceKeyframe ? 1 : 0
            lock.unlock()
            if viewing {
                DesktopLog.write(role: "host", event: "capture", "key=\(captureKey)")
            }
            scheduleEncode(becauseNewFrame: true)
        } else {
            scheduleEncode(becauseNewFrame: false)
        }
    }

    private func encodeLatest(becauseNewFrame: Bool) {
        lock.lock()
        let pending = pendingEncode
        guard becauseNewFrame || pending else {
            lock.unlock()
            return
        }
        let image = latestImage
        let hasViewer = destination != nil
        let now = Date().timeIntervalSince1970
        let rate = max(framesPerSecond, 1)
        let due = pending || now - lastPicture >= 1.0 / Double(rate)
        let session = compression
        var force = false
        let ready = image != nil && hasViewer && session != nil && !sendingPicture && due
        if ready {
            sendingPicture = true
            pendingEncode = false
            lastPicture = now
            force = forceKeyframe
            forceKeyframe = false
            frameClock += 1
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
                self.send(sample)
                self.finishEncode(success: true, restoreKeyframe: false)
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
        sendingPicture = false
        var followUp = false
        if success {
            if frameWaiting {
                frameWaiting = false
                pendingEncode = true
                followUp = true
            }
        } else {
            pendingEncode = true
            if restoreKeyframe { forceKeyframe = true }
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
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw DesktopError.noDisplay
        }
        let modes = (CGDisplayCopyAllDisplayModes(mainID, nil) as? [CGDisplayMode]) ?? []
        let native = modes.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        let pixelWidth = CGFloat(native?.pixelWidth ?? CGDisplayPixelsWide(mainID))
        let pixelHeight = CGFloat(native?.pixelHeight ?? CGDisplayPixelsHigh(mainID))
        let scale = min(1, 3840 / max(pixelWidth, 1), 2160 / max(pixelHeight, 1))
        var width = Int((pixelWidth * scale).rounded()) & ~1
        var height = Int((pixelHeight * scale).rounded()) & ~1
        width = max(width, 2)
        height = max(height, 2)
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
        guard status == noErr, let session else { throw DesktopError.encoder("The hardware encoder could not start.") }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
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

    private func send(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let total = CMBlockBufferGetDataLength(block)
        guard total > 0 else { return }
        var bytes = Data(count: total)
        let copied = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: base)
        }
        guard copied == kCMBlockBufferNoErr else { return }
        let keyframe = sample.isSync
        let sets = keyframe ? parameterSets(sample) : []
        let payload = annexBitstream(sets: sets, sample: bytes, lengthSize: nalLength(sample))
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
        let marked = keyframe && !sets.isEmpty
        let keyBit = marked ? 1 : 0
        DesktopLog.write(role: "host", event: "encode", "frame=\(id) key=\(keyBit) bytes=\(payload.count) w=\(width) h=\(height)")
        guard let address, let key, key.count == 32 else {
            DesktopLog.write(role: "host", event: "drop", "frame=\(id) key=\(keyBit) reason=no-key")
            return
        }
        let packets = DesktopPacket.protectedVideoPackets(session: session, frameID: id, timestamp: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000)), width: width, height: height, keyframe: marked, payload: payload)
        var failed = false
        for packet in packets where !socket.send(DesktopGuard.protect(packet, key: key), to: address) {
            failed = true
        }
        let port = UInt16(bigEndian: address.sin_port)
        if failed {
            DesktopLog.write(role: "host", event: "drop", "frame=\(id) key=\(keyBit) reason=socket")
        } else {
            DesktopLog.write(role: "host", event: "send", "frame=\(id) key=\(keyBit) packets=\(packets.count) to=\(DesktopSocket.host(address)):\(port)")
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

    private func receive(_ packet: DesktopPacket, from address: sockaddr_in) {
        lock.lock()
        let key = sessionKey
        let currentAgree = agree
        lock.unlock()
        guard let packet = DesktopGuard.reveal(packet, key: key) else {
            if packet.kind == .requestKeyframe {
                DesktopLog.write(role: "host", event: "drop", "key=1 reason=reveal")
            }
            return
        }
        switch packet.kind {
        case .hello:
            DesktopLog.write(role: "host", event: "hello", "key=0")
            let host = DesktopSocket.host(address)
            lock.lock()
            let peer = knownPeers.first { $0.host == host }
            lock.unlock()
            let caller = Self.callerID(packet.payload) ?? peer?.id
            var learned: Data?
            if let caller, let peerKey = Self.peerPublic(packet.payload), let secret = currentAgree?(caller, peerKey), secret.count == 32 {
                learned = secret
            }
            lock.lock()
            if let learned {
                let firstKey = sessionKey?.count != 32
                sessionKey = learned
                if firstKey {
                    forceKeyframe = true
                    pendingEncode = true
                }
                DesktopLog.write(role: "host", event: "agree", "key=0")
            } else if Self.peerPublic(packet.payload) != nil {
                DesktopLog.write(role: "host", event: "drop", "key=0 reason=agree")
            }
            if let current = destination, Self.sameViewer(current, address) {
                let again = sessionKey?.count == 32
                let session = sessionID
                let reply = localPublic ?? Data()
                lock.unlock()
                if again, reply.count == 65 {
                    DesktopLog.write(role: "host", event: "accept", "key=0")
                    socket.send(DesktopPacket(kind: .accept, flags: DesktopPacket.naturalScrollFlag, session: session, payload: reply), to: address)
                    scheduleEncode(becauseNewFrame: false)
                }
                return
            }
            let known = allowed.known(caller, host: host)
            let busy = destination != nil
            if busy, !known {
                let session = sessionID
                lock.unlock()
                socket.send(DesktopPacket(kind: .reject, session: session), to: address)
                return
            }
            let fresh = pending == nil
            pending = address
            pendingID = caller
            let name = peer?.name ?? "A Mac"
            pendingName = name
            lock.unlock()
            if known {
                allow()
            } else if fresh {
                DispatchQueue.main.async { [weak self] in self?.onHello?(name) }
            }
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
                DesktopLog.write(role: "host", event: "keyframe", "key=1")
                scheduleEncode(becauseNewFrame: false)
            }
        case .mouseMove:
            guard controls(address), newer(packet.frameID, than: lastMouse) else { return }
            lastMouse = packet.frameID
            move(packet)
        case .mouseButton, .key, .scroll:
            guard controls(address), remember(packet.frameID) else { return }
            apply(packet)
        default:
            break
        }
    }

    private static func sameViewer(_ left: sockaddr_in, _ right: sockaddr_in) -> Bool {
        left.sin_addr.s_addr == right.sin_addr.s_addr && left.sin_port == right.sin_port
    }

    private static func callerID(_ payload: Data) -> UUID? {
        guard payload.count >= 36, let text = String(data: payload.prefix(36), encoding: .utf8) else { return nil }
        return UUID(uuidString: text)
    }

    private static func peerPublic(_ payload: Data) -> Data? {
        guard payload.count >= 101 else { return nil }
        return payload.subdata(in: 36..<101)
    }

    private func controls(_ address: sockaddr_in) -> Bool {
        lock.lock()
        let current = destination
        lock.unlock()
        guard let current else { return false }
        return current.sin_addr.s_addr == address.sin_addr.s_addr && current.sin_port == address.sin_port
    }

    private func remember(_ sequence: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if appliedInput.contains(sequence) { return false }
        appliedInput.insert(sequence)
        if appliedInput.count > 128 {
            appliedInput = Set(appliedInput.filter { newer(sequence, than: $0 &+ 64) == false || sequence &- $0 < 128 })
        }
        return true
    }

    private func pointer(of packet: DesktopPacket) -> CGPoint {
        let bounds = CGDisplayBounds(CGMainDisplayID())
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
            if let flag = modifierFlag(code) {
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

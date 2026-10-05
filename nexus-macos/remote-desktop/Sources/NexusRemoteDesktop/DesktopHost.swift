import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import VideoToolbox

final class DesktopHost: NSObject, SCStreamOutput, SCStreamDelegate {
    let socket: DesktopSocket
    var onHello: ((String) -> Void)?
    private let lock = NSLock()
    private var destination: sockaddr_in?
    private var pending: sockaddr_in?
    private var pendingName = "A Mac"
    private var sessionID: UInt32 = 0
    private var frameID: UInt32 = 0
    private var forceKeyframe = true
    private var encoding = false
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
    private var sentSets = false
    private var frameClock: Int64 = 0
    private var sendingPicture = false
    private var lastPicture: TimeInterval = 0
    private let pictures = CIContext(options: [.cacheIntermediates: false])
    private var lastMouse: UInt32 = 0
    private var appliedInput: Set<UInt32> = []
    private var knownPeers: [DesktopPeer] = []

    init(socket: DesktopSocket) {
        self.socket = socket
    }

    func setPeers(_ peers: [DesktopPeer]) {
        lock.lock()
        knownPeers = peers
        lock.unlock()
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
        socket.close()
    }

    func allow() {
        lock.lock()
        let address = pending
        destination = pending
        pending = nil
        forceKeyframe = true
        pendingEncode = true
        let session = sessionID
        lock.unlock()
        if let address {
            socket.send(DesktopPacket(kind: .accept, session: session), to: address)
        }
        encodeLatest(becauseNewFrame: false)
    }

    func reject() {
        lock.lock()
        let address = pending
        pending = nil
        let session = sessionID
        lock.unlock()
        if let address {
            socket.send(DesktopPacket(kind: .reject, session: session), to: address)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if let image = sampleBuffer.imageBuffer {
            lock.lock()
            latestImage = image
            lock.unlock()
            encodeLatest(becauseNewFrame: true)
        } else {
            encodeLatest(becauseNewFrame: false)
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
        let address = destination
        let now = Date().timeIntervalSince1970
        let due = pending || now - lastPicture >= 0.1
        let ready = image != nil && address != nil && !sendingPicture && due
        if ready {
            sendingPicture = true
            pendingEncode = false
            lastPicture = now
        }
        let session = sessionID
        let width = captureWidth
        let height = captureHeight
        lock.unlock()
        guard ready, let image, let address else { return }
        defer {
            lock.lock()
            sendingPicture = false
            lock.unlock()
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let jpeg = pictures.jpegRepresentation(of: CIImage(cvPixelBuffer: image), colorSpace: colorSpace, options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.55]) else {
            lock.lock()
            pendingEncode = true
            lock.unlock()
            return
        }
        lock.lock()
        let id = frameID
        frameID &+= 1
        lock.unlock()
        let packets = DesktopPacket.videoPackets(session: session, frameID: id, timestamp: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000)), width: UInt16(clamping: width), height: UInt16(clamping: height), keyframe: false, picture: true, payload: jpeg)
        for (index, packet) in packets.enumerated() {
            socket.send(packet, to: address)
            if index % 8 == 7 { usleep(100) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {}

    private func startCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw DesktopError.noDisplay
        }
        let pixelWidth = CGFloat(CGDisplayPixelsWide(mainID))
        let pixelHeight = CGFloat(CGDisplayPixelsHigh(mainID))
        let longSide = max(pixelWidth, pixelHeight)
        let scale = longSide > 1280 ? 1280 / longSide : 1
        var width = Int((pixelWidth * scale).rounded()) & ~1
        var height = Int((pixelHeight * scale).rounded()) & ~1
        width = max(width, 2)
        height = max(height, 2)
        captureWidth = width
        captureHeight = height
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        configuration.queueDepth = 5
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.streamName = "Nexus"
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "nexus-desktop-capture"))
        try await stream.startCapture()
        self.stream = stream
        sessionID = UInt32.random(in: 1...UInt32.max)
    }

    private func openEncoder(width: Int, height: Int) throws {
        var session: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue] as CFDictionary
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
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: 20_000_000))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: 60))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 120))
        VTCompressionSessionPrepareToEncodeFrames(session)
        pixelPool = VTCompressionSessionGetPixelBufferPool(session)
        var pixelTransfer: VTPixelTransferSession?
        if VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &pixelTransfer) == noErr {
            transfer = pixelTransfer
        }
        compression = session
    }

    private func compatibleFrame(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        guard let pixelPool, let transfer else { return nil }
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelPool, &destination) == kCVReturnSuccess, let destination else { return nil }
        guard VTPixelTransferSessionTransferImage(transfer, from: source, to: destination) == noErr else { return nil }
        return destination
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
        if !sets.isEmpty {
            lock.lock()
            sentSets = true
            lock.unlock()
        }
        let prefix = VideoPayload.pack(parameterSets: sets, sample: Data())
        lock.lock()
        let address = destination
        let session = sessionID
        let id = frameID
        frameID &+= 1
        let width = UInt16(clamping: captureWidth)
        let height = UInt16(clamping: captureHeight)
        lock.unlock()
        guard let address else { return }
        var payload = Data()
        payload.reserveCapacity(prefix.count + bytes.count)
        payload.append(prefix)
        payload.append(bytes)
        let packets = DesktopPacket.videoPackets(session: session, frameID: id, timestamp: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000)), width: width, height: height, keyframe: keyframe && !sets.isEmpty, payload: payload)
        for (index, packet) in packets.enumerated() {
            socket.send(packet, to: address)
            if index % 8 == 7 { usleep(100) }
        }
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
        switch packet.kind {
        case .hello:
            lock.lock()
            let busy = destination != nil
            let name: String
            let fresh = pending == nil
            if !busy {
                pending = address
                name = knownPeers.first { $0.host == DesktopSocket.host(address) }?.name ?? "A Mac"
                pendingName = name
            } else {
                name = "A Mac"
            }
            let session = sessionID
            lock.unlock()
            if busy {
                socket.send(DesktopPacket(kind: .reject, session: session), to: address)
            } else if fresh {
                DispatchQueue.main.async { [weak self] in self?.onHello?(name) }
            }
        case .requestKeyframe:
            lock.lock()
            forceKeyframe = true
            pendingEncode = true
            lock.unlock()
            encodeLatest(becauseNewFrame: false)
        case .mouseMove:
            guard newer(packet.frameID, than: lastMouse) else { return }
            lastMouse = packet.frameID
            move(packet)
        case .mouseButton, .key, .scroll:
            guard remember(packet.frameID) else { return }
            apply(packet)
        default:
            break
        }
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

    private func move(_ packet: DesktopPacket) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let local = DesktopPointer.displayPosition(frameX: packet.width, frameY: packet.height, frameWidth: captureWidth, frameHeight: captureHeight, display: CGRect(origin: .zero, size: bounds.size))
        CGDisplayMoveCursorToPoint(CGMainDisplayID(), local)
    }

    private func apply(_ packet: DesktopPacket) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let local = DesktopPointer.displayPosition(frameX: packet.width, frameY: packet.height, frameWidth: captureWidth, frameHeight: captureHeight, display: CGRect(origin: .zero, size: bounds.size))
        let global = CGPoint(x: bounds.minX + local.x, y: bounds.minY + local.y)
        switch packet.kind {
        case .mouseButton:
            let button = packet.payload.first ?? 0
            let down = packet.payload.dropFirst().first == 1
            let type: CGEventType
            let cgButton: CGMouseButton
            switch button {
            case 1:
                type = down ? .rightMouseDown : .rightMouseUp
                cgButton = .right
            default:
                type = down ? .leftMouseDown : .leftMouseUp
                cgButton = .left
            }
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: global, mouseButton: cgButton)?.post(tap: .cghidEventTap)
        case .key:
            let bytes = [UInt8](packet.payload)
            guard bytes.count >= 3 else { return }
            let code = CGKeyCode(readU16(bytes, 0))
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: bytes[2] == 1)?.post(tap: .cghidEventTap)
        case .scroll:
            let bytes = [UInt8](packet.payload)
            guard bytes.count >= 2 else { return }
            let delta = Int16(bitPattern: readU16(bytes, 0))
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(delta), wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        default:
            break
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

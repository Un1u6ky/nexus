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
    private var pendingName = "A Mac"
    private var sessionID: UInt32 = 0
    private var frameID: UInt32 = 0
    private var forceKeyframe = true
    private var encoding = false
    private var compression: VTCompressionSession?
    private var stream: SCStream?
    private var running = false
    private var receiveThread: Thread?
    private var captureWidth = 0
    private var captureHeight = 0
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
        stream?.stopCapture { _ in }
        stream = nil
        if let compression {
            VTCompressionSessionInvalidate(compression)
        }
        compression = nil
        socket.close()
        lock.lock()
        destination = nil
        pending = nil
        lock.unlock()
    }

    func allow() {
        lock.lock()
        let address = pending
        destination = pending
        pending = nil
        forceKeyframe = true
        let session = sessionID
        lock.unlock()
        if let address {
            socket.send(DesktopPacket(kind: .accept, session: session), to: address)
        }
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
        guard type == .screen, sampleBuffer.isValid, let image = sampleBuffer.imageBuffer else { return }
        lock.lock()
        let busy = encoding || destination == nil || compression == nil
        if !busy { encoding = true }
        let key = forceKeyframe
        if key { forceKeyframe = false }
        lock.unlock()
        guard !busy else { return }
        var flags = VTEncodeInfoFlags()
        let properties = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            compression!,
            imageBuffer: image,
            presentationTimeStamp: sampleBuffer.presentationTimeStamp,
            duration: sampleBuffer.duration,
            frameProperties: properties,
            infoFlagsOut: &flags,
            outputHandler: { [weak self] status, _, sample in
            defer {
                self?.lock.lock()
                self?.encoding = false
                self?.lock.unlock()
            }
            guard status == noErr, let sample else { return }
            self?.send(sample)
        })
        if status != noErr {
            lock.lock()
            encoding = false
            lock.unlock()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {}

    private func startCapture() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw DesktopError.noDisplay
        }
        let bounds = CGDisplayBounds(mainID)
        let longSide = max(bounds.width, bounds.height)
        let scale = longSide > 1920 ? 1920 / longSide : 1
        var width = Int((bounds.width * scale).rounded()) & ~1
        var height = Int((bounds.height * scale).rounded()) & ~1
        width = max(width, 2)
        height = max(height, 2)
        captureWidth = width
        captureHeight = height
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 1
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.showsCursor = true
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "nexus-desktop-capture"))
        try await stream.startCapture()
        self.stream = stream
        try openEncoder(width: width, height: height)
        sessionID = UInt32.random(in: 1...UInt32.max)
    }

    private func openEncoder(width: Int, height: Int) throws {
        var session: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanTrue] as CFDictionary
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec,
            imageBufferAttributes: nil,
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
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [2_500_000, 1] as CFArray)
        VTCompressionSessionPrepareToEncodeFrames(session)
        compression = session
    }

    private func send(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var total = 0
        var lengthAt = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &lengthAt, totalLengthOut: &total, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, lengthAt == total else { return }
        let keyframe = sample.isSync
        let sets = keyframe ? parameterSets(sample) : []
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
        sendFrame(prefix: prefix, sample: UnsafeRawPointer(pointer), sampleLength: total, keyframe: keyframe, session: session, frameID: id, width: width, height: height, to: address)
    }

    private func sendFrame(prefix: Data, sample: UnsafeRawPointer, sampleLength: Int, keyframe: Bool, session: UInt32, frameID: UInt32, width: UInt16, height: UInt16, to address: sockaddr_in) {
        let total = prefix.count + sampleLength
        let count = max(1, (total + DesktopPacket.maxPayload - 1) / DesktopPacket.maxPayload)
        var prefixOffset = 0
        var sampleOffset = 0
        for index in 0..<count {
            var room = DesktopPacket.maxPayload
            var vectors: [iovec] = []
            var header = [UInt8](repeating: 0, count: DesktopPacket.headerSize)
            let packet = DesktopPacket(
                kind: .video,
                flags: keyframe ? DesktopPacket.keyframeFlag : 0,
                session: session,
                frameID: frameID,
                fragmentIndex: UInt16(index),
                fragmentCount: UInt16(count),
                timestamp: UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000)),
                width: width,
                height: height
            )
            packet.writeHeader(into: &header)
            prefix.withUnsafeBytes { prefixBytes in
                header.withUnsafeMutableBytes { raw in
                    vectors.append(iovec(iov_base: UnsafeMutableRawPointer(mutating: raw.baseAddress), iov_len: raw.count))
                    if prefixOffset < prefix.count, let base = prefixBytes.baseAddress {
                        let take = min(room, prefix.count - prefixOffset)
                        vectors.append(iovec(iov_base: UnsafeMutableRawPointer(mutating: base.advanced(by: prefixOffset)), iov_len: take))
                        prefixOffset += take
                        room -= take
                    }
                    if room > 0, sampleOffset < sampleLength {
                        let take = min(room, sampleLength - sampleOffset)
                        vectors.append(iovec(iov_base: UnsafeMutableRawPointer(mutating: sample.advanced(by: sampleOffset)), iov_len: take))
                        sampleOffset += take
                    }
                    socket.sendVectors(vectors, to: address)
                }
            }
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
            } else {
                DispatchQueue.main.async { [weak self] in self?.onHello?(name) }
            }
        case .requestKeyframe:
            lock.lock()
            forceKeyframe = true
            lock.unlock()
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
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool { return !notSync }
        return true
    }
}

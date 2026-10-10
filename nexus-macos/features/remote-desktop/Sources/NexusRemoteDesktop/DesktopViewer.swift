import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import VideoToolbox

final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var width = 0
    private var height = 0

    func store(_ buffer: CVPixelBuffer, width: Int, height: Int) {
        lock.lock()
        self.buffer = buffer
        self.width = width
        self.height = height
        lock.unlock()
    }

    func clear() {
        lock.lock()
        buffer = nil
        width = 0
        height = 0
        lock.unlock()
    }

    func load() -> (CVPixelBuffer, Int, Int)? {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer else { return nil }
        return (buffer, width, height)
    }
}

final class DesktopViewer {
    let frames = FrameStore()
    var onPicture: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onStopped: (() -> Void)?
    var localID: UUID?
    private var remoteID: UUID?
    private var localPublic: Data?
    private var sessionKey: Data?
    private var agree: ((UUID, Data) -> Data?)?
    private var accepted = false
    private var socket: DesktopSocket?
    private var host: sockaddr_in?
    private var running = false
    private var assembler = FrameAssembler()
    private var format: CMVideoFormatDescription?
    private var decompression: VTDecompressionSession?
    private var inputSequence: UInt32 = 0
    private var lastRecv: UInt32?
    private var lastReveal: UInt32?
    private var frameWidth = 0
    private var frameHeight = 0
    private var generation: UInt64 = 0
    private var lastVideo: ContinuousClock.Instant?
    private var decoder: Unmanaged<DecodeContext>?
    private var waitingForKeyframe = false
    private var keyframeRequestedAt: ContinuousClock.Instant?
    private var needsKeyframe = false
    private var irapFrames: Set<UInt32> = []
    private let lock = NSLock()

    func setIdentity(publicKey: Data?, agree: ((UUID, Data) -> Data?)?) {
        lock.lock()
        localPublic = publicKey?.count == 65 ? publicKey : nil
        self.agree = agree
        lock.unlock()
    }

    func open(host: String, port: UInt16, remoteID: UUID? = nil) throws {
        let socket = try DesktopSocket()
        _ = try socket.bind()
        guard let address = DesktopSocket.address(host: host, port: port) else {
            throw DesktopError.socket("The computer address could not be used.")
        }
        self.socket = socket
        self.host = address
        accepted = false
        lock.lock()
        let token = generation
        running = true
        lock.unlock()
        self.remoteID = remoteID
        var payload = localID.map { Data($0.uuidString.lowercased().utf8) } ?? Data()
        if let localPublic, localPublic.count == 65 { payload.append(localPublic) }
        DesktopLog.write(role: "viewer", event: "hello", "key=0")
        socket.send(DesktopPacket(kind: .hello, payload: payload), to: address)
        let thread = Thread { [weak self] in
            while let self, self.isSession(token) {
                guard let (packet, _) = socket.receive() else {
                    if !self.isSession(token) { break }
                    continue
                }
                self.receive(packet)
            }
        }
        thread.name = "nexus-desktop-view"
        thread.start()
    }

    func close() {
        lock.lock()
        generation &+= 1
        lastVideo = nil
        running = false
        waitingForKeyframe = false
        keyframeRequestedAt = nil
        needsKeyframe = false
        irapFrames.removeAll()
        lock.unlock()
        accepted = false
        format = nil
        assembler = FrameAssembler()
        if let decompression {
            VTDecompressionSessionWaitForAsynchronousFrames(decompression)
            VTDecompressionSessionInvalidate(decompression)
        }
        decompression = nil
        releaseDecoder()
        socket?.close()
        socket = nil
        frames.clear()
    }

    func hasRecentVideo(within milliseconds: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let lastVideo else { return false }
        return lastVideo.duration(to: .now) < .milliseconds(milliseconds)
    }

    func move(viewX: CGFloat, viewY: CGFloat, viewWidth: CGFloat, viewHeight: CGFloat) {
        guard accepted else { return }
        let point = DesktopPointer.framePosition(viewX: viewX, viewY: viewY, viewWidth: viewWidth, viewHeight: viewHeight, frameWidth: frameWidth, frameHeight: frameHeight)
        send(DesktopPacket(kind: .mouseMove, frameID: nextSequence(), width: point.x, height: point.y))
    }

    func button(_ button: UInt8, down: Bool, viewX: CGFloat, viewY: CGFloat, viewWidth: CGFloat, viewHeight: CGFloat) {
        guard accepted else { return }
        let point = DesktopPointer.framePosition(viewX: viewX, viewY: viewY, viewWidth: viewWidth, viewHeight: viewHeight, frameWidth: frameWidth, frameHeight: frameHeight)
        send(DesktopPacket(kind: .mouseButton, frameID: nextSequence(), width: point.x, height: point.y, payload: Data([button, down ? 1 : 0])))
    }

    func key(_ code: UInt16, down: Bool) {
        guard accepted else { return }
        var big = code.bigEndian
        var payload = Data(bytes: &big, count: 2)
        payload.append(down ? 1 : 0)
        send(DesktopPacket(kind: .key, frameID: nextSequence(), payload: payload))
    }

    func scroll(_ delta: Int16) {
        guard accepted else { return }
        var big = UInt16(bitPattern: delta).bigEndian
        send(DesktopPacket(kind: .scroll, frameID: nextSequence(), payload: Data(bytes: &big, count: 2)))
    }

    private func nextSequence() -> UInt32 {
        lock.lock()
        inputSequence &+= 1
        let value = inputSequence
        lock.unlock()
        return value
    }

    private func send(_ packet: DesktopPacket) {
        guard let socket, let host else { return }
        lock.lock()
        let key = sessionKey
        lock.unlock()
        if packet.kind != .hello, key?.count != 32 { return }
        socket.send(DesktopGuard.protect(packet, key: key), to: host)
    }

    private func receive(_ packet: DesktopPacket) {
        lock.lock()
        let key = sessionKey
        lock.unlock()
        guard let packet = DesktopGuard.reveal(packet, key: key) else {
            if packet.kind == .video || packet.kind == .parity || packet.kind == .parity2, lastReveal != packet.frameID {
                lastReveal = packet.frameID
                DesktopLog.write(role: "viewer", event: "drop", "frame=\(packet.frameID) key=\(packet.isKeyframe ? 1 : 0) reason=reveal")
            }
            return
        }
        switch packet.kind {
        case .accept:
            accepted = true
            var agreed = false
            if packet.payload.count == 65, let remoteID, let secret = agree?(remoteID, packet.payload), secret.count == 32 {
                lock.lock()
                sessionKey = secret
                lock.unlock()
                agreed = true
                requestKeyframe()
            }
            DesktopLog.write(role: "viewer", event: "accept", "key=0 agreed=\(agreed ? 1 : 0)")
            DispatchQueue.main.async { [weak self] in self?.onStatus?("Connected.") }
        case .reject:
            let connected = accepted
            accepted = false
            DispatchQueue.main.async { [weak self] in
                if connected {
                    self?.onStopped?()
                } else {
                    self?.onStatus?("The other computer declined the screen.")
                }
            }
        case .video, .parity, .parity2:
            if lastRecv != packet.frameID {
                lastRecv = packet.frameID
                DesktopLog.write(role: "viewer", event: "recv", "frame=\(packet.frameID) key=\(packet.isKeyframe ? 1 : 0)")
            }
            if let frame = assembler.ingest(packet) {
                if assembler.replacedUnfinishedFrame {
                    DesktopLog.write(role: "viewer", event: "drop", "frame=\(assembler.droppedID) key=\(assembler.droppedKeyframe ? 1 : 0) reason=replaced missing=\(assembler.droppedMissing)")
                }
                DesktopLog.write(role: "viewer", event: "frame", "frame=\(frame.id) key=\(frame.isKeyframe ? 1 : 0) bytes=\(frame.payload.count)")
                if frame.width != 0 { frameWidth = Int(frame.width) }
                if frame.height != 0 { frameHeight = Int(frame.height) }
                if frame.isPicture {
                    showPicture(frame)
                    return
                }
                if assembler.replacedUnfinishedFrame || assembler.skippedFrame {
                    needsKeyframe = true
                    if !frame.isKeyframe {
                        requestKeyframe()
                    }
                }
                decode(frame)
            } else if assembler.replacedUnfinishedFrame {
                DesktopLog.write(role: "viewer", event: "drop", "frame=\(assembler.droppedID) key=\(assembler.droppedKeyframe ? 1 : 0) reason=replaced missing=\(assembler.droppedMissing)")
            }
        default:
            break
        }
    }

    private func requestKeyframe() {
        let now = ContinuousClock.now
        lock.lock()
        if waitingForKeyframe, let keyframeRequestedAt, milliseconds(since: keyframeRequestedAt) < 1000 {
            lock.unlock()
            return
        }
        waitingForKeyframe = true
        keyframeRequestedAt = now
        lock.unlock()
        DesktopLog.write(role: "viewer", event: "keyframe", "key=1")
        send(DesktopPacket(kind: .requestKeyframe))
    }

    private func noteKeyframeArrived() {
        lock.lock()
        waitingForKeyframe = false
        keyframeRequestedAt = nil
        lock.unlock()
    }

    private func showPicture(_ frame: AssembledFrame) {
        let data = frame.payload
        func fail() {
            DesktopLog.write(role: "viewer", event: "drop", "frame=\(frame.id) key=0 reason=decode")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            fail()
            return
        }
        let width = image.width
        let height = image.height
        guard width > 1, height > 1 else {
            fail()
            return
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer) == kCVReturnSuccess, let buffer else {
            fail()
            return
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            fail()
            return
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        noteFrame()
        frames.store(buffer, width: width, height: height)
        DesktopLog.write(role: "viewer", event: "show", "frame=\(frame.id) key=0")
        DispatchQueue.main.async { [weak self] in self?.onPicture?() }
    }

    private func decode(_ frame: AssembledFrame) {
        func fail() {
            DesktopLog.write(role: "viewer", event: "drop", "frame=\(frame.id) key=\(frame.isKeyframe ? 1 : 0) reason=decode")
            requestKeyframe()
        }
        guard let unpacked = HevcAccessUnit.accessUnit(frame.payload) else {
            fail()
            return
        }
        let irap = !unpacked.sets.isEmpty || Self.isIrap(unpacked.sample)
        if irap, needsKeyframe, unpacked.sets.isEmpty, !reopenDecoder() {
            fail()
            return
        }
        if !unpacked.sets.isEmpty {
            guard prepare(sets: unpacked.sets) else {
                fail()
                return
            }
        }
        guard let format, let decompression else {
            fail()
            return
        }
        let sample = unpacked.sample
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: sample.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: sample.count, flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr, let block else {
            fail()
            return
        }
        sample.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: sample.count)
            }
        }
        var size = sample.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(frame.timestamp), timescale: 1000), decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer) == noErr, let buffer else {
            fail()
            return
        }
        if irap {
            lock.lock()
            irapFrames.insert(frame.id)
            lock.unlock()
        }
        var flags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(decompression, sampleBuffer: buffer, flags: [], frameRefcon: UnsafeMutableRawPointer(bitPattern: UInt(frame.id) &+ 1), infoFlagsOut: &flags)
        if status != noErr {
            fail()
        }
    }

    private func prepare(sets: [Data]) -> Bool {
        let storage = sets.map { $0 as NSData }
        var pointers = storage.map { UnsafePointer<UInt8>($0.bytes.assumingMemoryBound(to: UInt8.self)) }
        var sizes = storage.map(\.length)
        guard pointers.count == sets.count else { return false }
        var created: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: pointers.count, parameterSetPointers: &pointers, parameterSetSizes: &sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &created)
        guard status == noErr, let created else { return false }
        format = created
        return openSession(created)
    }

    private func reopenDecoder() -> Bool {
        guard let format else { return false }
        return openSession(format)
    }

    private func openSession(_ created: CMVideoFormatDescription) -> Bool {
        if let decompression {
            VTDecompressionSessionWaitForAsynchronousFrames(decompression)
            VTDecompressionSessionInvalidate(decompression)
        }
        decompression = nil
        releaseDecoder()
        let context = DecodeContext(viewer: self, token: sessionToken())
        let retained = Unmanaged.passRetained(context)
        lock.lock()
        decoder = retained
        lock.unlock()
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var callback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { refcon, source, status, _, image, _, _ in
                guard let refcon else { return }
                let context = Unmanaged<DecodeContext>.fromOpaque(refcon).takeUnretainedValue()
                context.viewer?.finishDecode(source: source, status: status, image: image, session: context.token)
            },
            decompressionOutputRefCon: retained.toOpaque()
        )
        var session: VTDecompressionSession?
        let createdSession = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: created, decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary, outputCallback: &callback, decompressionSessionOut: &session)
        guard createdSession == noErr, let session else {
            releaseDecoder()
            return false
        }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        decompression = session
        return true
    }

    private func finishDecode(source: UnsafeMutableRawPointer?, status: OSStatus, image: CVImageBuffer?, session: UInt64) {
        let id = source.map { UInt32(truncatingIfNeeded: UInt(bitPattern: $0) &- 1) }
        lock.lock()
        let current = running && generation == session
        let recovered = current && (id.map { irapFrames.remove($0) != nil } ?? false)
        lock.unlock()
        guard current else { return }
        guard status == noErr, let image else {
            DesktopLog.write(role: "viewer", event: "drop", "frame=\(id ?? 0) key=\(recovered ? 1 : 0) reason=decode")
            requestKeyframe()
            return
        }
        if recovered {
            needsKeyframe = false
            noteKeyframeArrived()
        }
        noteFrame()
        DesktopLog.write(role: "viewer", event: "show", "frame=\(id ?? 0) key=\(recovered ? 1 : 0)")
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        frames.store(image, width: width, height: height)
        DispatchQueue.main.async { [weak self] in self?.onPicture?() }
    }

    private static func isIrap(_ sample: Data) -> Bool {
        let bytes = [UInt8](sample)
        var offset = 0
        while offset + 5 <= bytes.count {
            let length = (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            let header = offset + 4
            guard length > 0, header < bytes.count else { return false }
            let kind = (bytes[header] >> 1) & 0x3F
            if (16...21).contains(kind) { return true }
            offset = header + length
        }
        return false
    }

    private func milliseconds(since start: ContinuousClock.Instant?) -> Int {
        guard let start else { return 0 }
        let parts = start.duration(to: .now).components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    private func sessionToken() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    private func isSession(_ token: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && generation == token
    }

    private func noteFrame() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        lastVideo = .now
        lock.unlock()
    }

    private func releaseDecoder() {
        lock.lock()
        let held = decoder
        decoder = nil
        lock.unlock()
        held?.release()
    }
}

private final class DecodeContext {
    weak var viewer: DesktopViewer?
    let token: UInt64

    init(viewer: DesktopViewer, token: UInt64) {
        self.viewer = viewer
        self.token = token
    }
}

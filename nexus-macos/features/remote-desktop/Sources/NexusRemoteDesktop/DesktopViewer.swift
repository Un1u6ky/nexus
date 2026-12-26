import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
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
    var onFps: ((Int) -> Void)?
    var onStatus: ((String) -> Void)?
    var onStopped: (() -> Void)?
    var onDecoded: ((CVPixelBuffer, UInt64) -> Void)?
    var localID: UUID?
    private var remoteID: UUID?
    private var localPublic: Data?
    private var sessionKey: Data?
    private var session: UInt32 = 0
    /// The keys of the challenges this viewer answered, by session. The host's accept names the one it took.
    private var offered: [UInt32: Data] = [:]
    /// The last sealed packet from the host. Silence for 5 seconds starts the hello again.
    private var lastHeard = ContinuousClock.now
    private var helloNonce = Data()
    private var helloPacket: DesktopPacket?
    private var lastHello = ContinuousClock.now
    private var lastKeepalive = ContinuousClock.now
    private var agree: ((UUID, Data) -> Data?)?
    private var accepted = false
    private var socket: DesktopSocket?
    private let decodeQueue = DispatchQueue(label: "nexus-desktop-decode")
    private var decodeSlots = DispatchSemaphore(value: 2)
    private var lastRecover: ContinuousClock.Instant?
    private var slotTimeouts = 0
    private var host: sockaddr_in?
    private var running = false
    private var assembler = FrameAssembler()
    private var format: CMVideoFormatDescription?
    private var decompression: VTDecompressionSession?
    private var inputSequence: UInt32 = 0
    private var frameWidth = 0
    private var frameHeight = 0
    private var generation: UInt64 = 0
    private var lastTraffic: ContinuousClock.Instant?
    private var decoder: Unmanaged<DecodeContext>?
    private var waitingForKeyframe = false
    private var keyframeRequestedAt: ContinuousClock.Instant?
    private var needsKeyframe = false
    private var lossSince: ContinuousClock.Instant?
    private var irapFrames: Set<UInt32> = []
    private var rate = FrameRateMeter()
    private var cursor = DesktopCursorFrame()
    private var cursorParts: [UInt32: [Data?]] = [:]
    private let lock = NSLock()

    func setIdentity(publicKey: Data?, agree: ((UUID, Data) -> Data?)?) {
        lock.lock()
        localPublic = publicKey?.count == 65 ? publicKey : nil
        self.agree = agree
        lock.unlock()
    }

    /// `display` asks the host for a new virtual monitor of that many pixels instead of an existing screen.
    func open(host: String, port: UInt16, remoteID: UUID? = nil, display: (width: Int, height: Int)? = nil) throws {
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
        // A rotating id and a fresh nonce, never the device id or key: the host reads the id back through its core.
        let nonce = DesktopHandshake.nonce()
        let payload = DesktopHandshake.hello(id: localID ?? UUID(), nonce: nonce)
        let hello: DesktopPacket
        if let display {
            hello = DesktopPacket(
                kind: .hello,
                flags: DesktopPacket.virtualDisplayFlag,
                width: UInt16(clamping: display.width),
                height: UInt16(clamping: display.height),
                payload: payload
            )
        } else {
            hello = DesktopPacket(kind: .hello, payload: payload)
        }
        lock.lock()
        sessionKey = nil
        session = 0
        offered.removeAll()
        helloNonce = nonce
        helloPacket = hello
        lastHello = .now
        lock.unlock()
        socket.send(hello, to: address)
        let thread = Thread { [weak self] in
            while let self, self.isSession(token) {
                if let (packet, from) = socket.receive(), DesktopViewer.same(from, address) {
                    self.receive(packet)
                }
                if !self.isSession(token) { break }
                self.tick(socket, address)
            }
        }
        thread.name = "nexus-desktop-view"
        thread.start()
    }

    /// Until the host accepts, the hello goes again every second (UDP may lose it). After that a sealed keepalive
    /// every 2 seconds tells the host the viewer is still here.
    private func tick(_ socket: DesktopSocket, _ address: sockaddr_in) {
        let now = ContinuousClock.now
        lock.lock()
        // Accepted but silent: the host may have moved to a key whose accept was lost. A new hello sorts it out.
        let lost = accepted && now - lastHeard >= .seconds(5)
        let hello = accepted && !lost ? nil : helloPacket
        let dueHello = now - lastHello >= .seconds(1)
        let key = sessionKey
        let current = session
        let dueKeepalive = accepted && now - lastKeepalive >= .seconds(2)
        if hello != nil, dueHello { lastHello = now }
        if dueKeepalive { lastKeepalive = now }
        lock.unlock()
        if let hello, dueHello {
            socket.send(hello, to: address)
        }
        if dueKeepalive, let key {
            socket.send(DesktopGuard.protect(DesktopPacket(kind: .keepalive, session: current), key: key), to: address)
        }
    }

    static func same(_ left: sockaddr_in, _ right: sockaddr_in) -> Bool {
        left.sin_addr.s_addr == right.sin_addr.s_addr && left.sin_port == right.sin_port
    }

    func close() {
        // Tell the host this viewer is gone, so a virtual monitor made for it is removed.
        lock.lock()
        let current = session
        helloPacket = nil
        lock.unlock()
        if let socket, let host {
            socket.send(DesktopPacket(kind: .reject, session: current), to: host)
        }
        lock.lock()
        generation &+= 1
        lastTraffic = nil
        slotTimeouts = 0
        running = false
        waitingForKeyframe = false
        keyframeRequestedAt = nil
        needsKeyframe = false
        lossSince = nil
        irapFrames.removeAll()
        rate = FrameRateMeter()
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
        lock.lock()
        cursor = DesktopCursorFrame()
        cursorParts.removeAll()
        lock.unlock()
    }

    func hasRecentTraffic(within milliseconds: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let lastTraffic else { return false }
        return lastTraffic.duration(to: .now) < .milliseconds(milliseconds)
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

    func key(_ code: UInt16, down: Bool, modifiers: UInt8 = 0) {
        guard accepted else { return }
        var big = code.bigEndian
        var payload = Data(bytes: &big, count: 2)
        payload.append(down ? 1 : 0)
        payload.append(modifiers)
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
        var packet = packet
        packet.session = session
        lock.unlock()
        guard let key, key.count == 32 else { return }
        socket.send(DesktopGuard.protect(packet, key: key), to: host)
    }

    private func receive(_ raw: DesktopPacket) {
        switch raw.kind {
        case .challenge:
            answer(raw)
            return
        case .accept:
            // Sealed with the key of the challenge this viewer answered, for that session.
            lock.lock()
            let key = offered[raw.session]
            lock.unlock()
            guard let key, DesktopGuard.reveal(raw, key: key) != nil else { return }
            lock.lock()
            let first = !accepted
            sessionKey = key
            session = raw.session
            accepted = true
            lastKeepalive = .now
            lastHeard = .now
            lock.unlock()
            requestKeyframe()
            if first {
                DispatchQueue.main.async { [weak self] in self?.onStatus?(String(localized: "Connected.")) }
            }
            return
        default:
            break
        }
        lock.lock()
        let key = sessionKey
        let current = session
        lock.unlock()
        if raw.kind == .reject {
            // An open reject: before a session any, after it only one for this session.
            lock.lock()
            let mine = !accepted || raw.session == current
            lock.unlock()
            if !mine { return }
        } else if raw.session != current {
            return
        }
        guard let packet = DesktopGuard.reveal(raw, key: key) else { return }
        if !DesktopGuard.clear(packet.kind) {
            lock.lock()
            lastHeard = .now
            lock.unlock()
        }
        switch packet.kind {
        case .keepalive:
            noteTraffic()
        case .reject:
            let connected = accepted
            accepted = false
            DispatchQueue.main.async { [weak self] in
                if connected {
                    self?.onStopped?()
                } else {
                    self?.onStatus?(String(localized: "The other computer declined the screen."))
                }
            }
        case .video, .parity, .parity2:
            noteTraffic()
            askIfLossLasts()
            let frame = assembler.ingest(packet)
            if assembler.replacedUnfinishedFrame || assembler.skippedFrame {
                noteLoss()
            }
            if let frame {
                if frame.width != 0 { frameWidth = Int(frame.width) }
                if frame.height != 0 { frameHeight = Int(frame.height) }
                askAfterRecovery(keyframe: frame.isKeyframe)
                decodeQueue.async { [weak self] in
                    guard let self else { return }
                    let slots = self.decodeSlots
                    if slots.wait(timeout: .now() + .milliseconds(300)) == .timedOut {
                        self.noteSlotTimeout()
                        return
                    }
                    self.clearSlotTimeouts()
                    self.decode(frame, slots: slots)
                }
            }
        case .cursor:
            noteTraffic()
            ingestCursor(packet)
        default:
            break
        }
    }

    /// The host answered the hello with its nonce. The core gives the session key only for a trusted host; the
    /// sealed answer proves this viewer holds it.
    private func answer(_ challenge: DesktopPacket) {
        guard challenge.payload.count == DesktopPacket.nonceSize, challenge.session != 0, let remoteID, let socket, let host else { return }
        lock.lock()
        let nonce = helloNonce
        let currentAgree = agree
        let known = offered[challenge.session]
        lock.unlock()
        guard let key = known ?? currentAgree?(remoteID, DesktopHandshake.context(viewer: nonce, host: Data(challenge.payload))), key.count == 32 else { return }
        lock.lock()
        if offered.count >= 16 { offered.removeAll() }
        offered[challenge.session] = key
        lock.unlock()
        socket.send(DesktopGuard.protect(DesktopPacket(kind: .answer, session: challenge.session), key: key), to: host)
    }

    /// A frame was lost. The keyframe is not asked for yet: during the same hiccup it would be lost too.
    private func noteLoss() {
        lock.lock()
        if lossSince == nil {
            lossSince = .now
        }
        lock.unlock()
        needsKeyframe = true
    }

    /// Asks for the keyframe once the network is back, judged the way Moonlight does: the first frame after a loss
    /// that arrived whole. When nothing arrives whole for a second, it asks anyway so the picture cannot stay frozen.
    private func askAfterRecovery(keyframe: Bool) {
        lock.lock()
        let pending = lossSince != nil
        lossSince = nil
        lock.unlock()
        if pending, !keyframe {
            requestKeyframe()
        }
    }

    private func askIfLossLasts() {
        lock.lock()
        let waited = lossSince.map { milliseconds(since: $0) } ?? 0
        if waited >= 1000 {
            lossSince = .now
        }
        lock.unlock()
        if waited >= 1000 {
            requestKeyframe()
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
        send(DesktopPacket(kind: .requestKeyframe))
    }

    private func noteKeyframeArrived() {
        lock.lock()
        waitingForKeyframe = false
        keyframeRequestedAt = nil
        lock.unlock()
    }

    private func noteSlotTimeout() {
        lock.lock()
        slotTimeouts += 1
        let repeated = slotTimeouts >= 2
        lock.unlock()
        if repeated {
            recoverDecoder()
        }
    }

    private func clearSlotTimeouts() {
        lock.lock()
        slotTimeouts = 0
        lock.unlock()
    }

    private func recoverDecoder() {
        let now = ContinuousClock.now
        lock.lock()
        if let lastRecover, milliseconds(since: lastRecover) < 1000 {
            lock.unlock()
            return
        }
        lastRecover = now
        slotTimeouts = 0
        let session = decompression
        decompression = nil
        needsKeyframe = true
        lock.unlock()
        decodeSlots = DispatchSemaphore(value: 2)
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        requestKeyframe()
    }

    private func decode(_ frame: AssembledFrame, slots: DispatchSemaphore) {
        func fail() {
            slots.signal()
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
        let pass = DecodePass(id: frame.id) {
            slots.signal()
        }
        let retained = Unmanaged.passRetained(pass)
        var flags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(decompression, sampleBuffer: buffer, flags: ._EnableAsynchronousDecompression, frameRefcon: retained.toOpaque(), infoFlagsOut: &flags)
        if status != noErr {
            retained.release()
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
        let specification = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: kCFBooleanTrue] as CFDictionary
        var callback = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: { refcon, source, status, _, image, _, _ in
                guard let refcon, let source else { return }
                let context = Unmanaged<DecodeContext>.fromOpaque(refcon).takeUnretainedValue()
                let pass = Unmanaged<DecodePass>.fromOpaque(source).takeRetainedValue()
                pass.complete()
                context.viewer?.finishDecode(id: pass.id, status: status, image: image, session: context.token)
            },
            decompressionOutputRefCon: retained.toOpaque()
        )
        var session: VTDecompressionSession?
        let createdSession = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: created, decoderSpecification: specification, imageBufferAttributes: attributes as CFDictionary, outputCallback: &callback, decompressionSessionOut: &session)
        guard createdSession == noErr, let session else {
            releaseDecoder()
            return false
        }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        decompression = session
        return true
    }

    func cursorFrame() -> DesktopCursorFrame? {
        lock.lock()
        defer { lock.unlock() }
        guard cursor.active else { return nil }
        return cursor
    }

    private func ingestCursor(_ packet: DesktopPacket) {
        if packet.flags & 2 != 0 {
            ingestCursorShape(packet)
            return
        }
        guard packet.flags & 1 != 0, packet.payload.count >= 8 else { return }
        let x = Int(packet.payload.withUnsafeBytes { $0.load(fromByteOffset: 0, as: Int32.self).bigEndian })
        let y = Int(packet.payload.withUnsafeBytes { $0.load(fromByteOffset: 4, as: Int32.self).bigEndian })
        let visible = packet.flags & 4 != 0
        lock.lock()
        cursor.x = x
        cursor.y = y
        cursor.visible = visible
        if cursor.generation > 0 {
            cursor.active = true
        }
        lock.unlock()
    }

    private func ingestCursorShape(_ packet: DesktopPacket) {
        let count = Int(packet.fragmentCount)
        guard count > 0, Int(packet.fragmentIndex) < count else { return }
        lock.lock()
        var parts = cursorParts[packet.frameID] ?? [Data?](repeating: nil, count: count)
        if parts.count != count {
            parts = [Data?](repeating: nil, count: count)
        }
        parts[Int(packet.fragmentIndex)] = packet.payload
        if parts.contains(where: { $0 == nil }) {
            cursorParts[packet.frameID] = parts
            lock.unlock()
            return
        }
        cursorParts.removeAll()
        var bytes = Data()
        for part in parts {
            if let part { bytes.append(part) }
        }
        let width = Int(packet.width)
        let height = Int(packet.height)
        let hotX = Int(Int16(bitPattern: UInt16((packet.timestamp >> 16) & 0xFFFF)))
        let hotY = Int(Int16(bitPattern: UInt16(packet.timestamp & 0xFFFF)))
        guard width > 0, height > 0, bytes.count == width * height * 4 else {
            lock.unlock()
            return
        }
        cursor.pixels = bytes
        cursor.width = width
        cursor.height = height
        cursor.hotX = hotX
        cursor.hotY = hotY
        cursor.generation += 1
        cursor.active = true
        lock.unlock()
    }

    private func finishDecode(id: UInt32, status: OSStatus, image: CVImageBuffer?, session: UInt64) {
        lock.lock()
        let current = running && generation == session
        let recovered = current && irapFrames.remove(id) != nil
        lock.unlock()
        guard current else { return }
        guard status == noErr, let image else {
            requestKeyframe()
            return
        }
        if recovered {
            needsKeyframe = false
            noteKeyframeArrived()
        }
        noteFrame()
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        frames.store(image, width: width, height: height)
        if let onDecoded {
            let micros = UInt64(max(0, Date().timeIntervalSince1970) * 1_000_000)
            onDecoded(image, micros)
        }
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

    private func noteTraffic() {
        lock.lock()
        if running {
            lastTraffic = .now
        }
        lock.unlock()
    }

    private func noteFrame() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        let fps = rate.advance(Int64(Date().timeIntervalSince1970 * 1000))
        lock.unlock()
        guard let fps else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onFps?(fps)
        }
    }

    private func releaseDecoder() {
        lock.lock()
        let held = decoder
        decoder = nil
        lock.unlock()
        held?.release()
    }
}

private final class DecodePass {
    let id: UInt32
    private let finish: () -> Void
    private let lock = NSLock()
    private var done = false

    init(id: UInt32, finish: @escaping () -> Void) {
        self.id = id
        self.finish = finish
    }

    func complete() {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first {
            finish()
        }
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

struct DesktopCursorFrame {
    var active = false
    var visible = true
    var x = 0
    var y = 0
    var hotX = 0
    var hotY = 0
    var width = 0
    var height = 0
    var pixels = Data()
    var generation = 0
}


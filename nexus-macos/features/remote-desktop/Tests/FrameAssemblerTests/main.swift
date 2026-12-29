import AppKit
import CoreGraphics
import Foundation
import CryptoKit
@testable import NexusRemoteDesktop

/// The test's pump thread reads this while the main thread clears it.
final class PumpFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var on: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let payload = Data("frame-two-payload".utf8)
let packets = DesktopPacket.videoPackets(session: 7, frameID: 2, timestamp: 20, width: 320, height: 180, keyframe: true, payload: payload)
check(packets.count >= 1, "a frame produces at least one packet")
var assembler = FrameAssembler()
var assembled: AssembledFrame?
for packet in packets {
    assembled = assembler.ingest(packet)
}
check(assembled?.payload == payload, "fragments rejoin into the original frame")
check(assembled?.isKeyframe == true, "the keyframe flag survives")
check(assembled?.width == 320 && assembled?.height == 180, "frame size survives")

var replaced = FrameAssembler()
let first = DesktopPacket(kind: .video, session: 1, frameID: 1, fragmentIndex: 0, fragmentCount: 2, width: 10, height: 10, payload: Data("old".utf8))
check(replaced.ingest(first) == nil, "an unfinished frame is not shown")
let second = DesktopPacket.videoPackets(session: 1, frameID: 2, timestamp: 2, width: 8, height: 8, keyframe: false, payload: Data("new".utf8))
var shown: AssembledFrame?
for packet in second {
    shown = replaced.ingest(packet) ?? shown
}
check(shown?.id == 2 && shown?.payload == Data("new".utf8), "a newer complete frame replaces an older unfinished one")
check(replaced.replacedUnfinishedFrame && !replaced.skippedFrame, "replacing an unfinished frame is not a skipped id")

var skipped = FrameAssembler()
let opened = DesktopPacket.videoPackets(session: 1, frameID: 1, timestamp: 1, width: 8, height: 8, keyframe: true, payload: Data("one".utf8))
var openedFrame: AssembledFrame?
for packet in opened {
    openedFrame = skipped.ingest(packet) ?? openedFrame
}
check(openedFrame?.id == 1, "the first frame is shown")
let jumped = DesktopPacket.videoPackets(session: 1, frameID: 3, timestamp: 3, width: 8, height: 8, keyframe: false, payload: Data("three".utf8))
var jumpedFrame: AssembledFrame?
for packet in jumped {
    jumpedFrame = skipped.ingest(packet) ?? jumpedFrame
}
check(jumpedFrame?.id == 3 && skipped.skippedFrame && !skipped.replacedUnfinishedFrame, "a fully skipped frame is not an unfinished replacement")

let late = DesktopPacket(kind: .video, session: 1, frameID: 1, fragmentIndex: 1, fragmentCount: 2, payload: Data("late".utf8))
check(replaced.ingest(late) == nil, "a late fragment does not become the picture")
check(replaced.currentFrameID == nil, "the late fragment does not reopen the old frame")

var bulky = Data(count: DesktopPacket.shardSize * 2 + 40)
for index in bulky.indices {
    bulky[index] = UInt8(truncatingIfNeeded: index &* 17)
}
let protected = DesktopPacket.protectedVideoPackets(session: 7, frameID: 8, timestamp: 80, width: 64, height: 64, keyframe: true, payload: bulky)
check(protected.contains { $0.kind == .parity }, "a frame carries a spare packet")
var lossy = FrameAssembler()
var restored: AssembledFrame?
var dropped = false
for packet in protected {
    if packet.kind == .video, !dropped {
        dropped = true
        continue
    }
    restored = lossy.ingest(packet) ?? restored
}
check(restored?.payload == bulky, "one missing piece is restored from the spare packet")

let packed = VideoPayload.pack(parameterSets: [Data([1, 2, 3]), Data([9])], sample: Data("sample".utf8))
let unpacked = VideoPayload.unpack(packed)
check(unpacked?.sets == [Data([1, 2, 3]), Data([9])], "parameter sets round-trip")
check(unpacked?.sample == Data("sample".utf8), "the sample follows the parameter sets")

let point = DesktopPointer.framePosition(viewX: 100, viewY: 50, viewWidth: 200, viewHeight: 100, frameWidth: 1920, frameHeight: 1080)
check(point.x == 960 && point.y == 540, "view coordinates map into the captured frame")
let display = DesktopPointer.displayPosition(frameX: 960, frameY: 540, frameWidth: 1920, frameHeight: 1080, display: CGRect(x: 0, y: 0, width: 1000, height: 500))
check(display.x == 500 && display.y == 250, "frame coordinates map onto the main display")

let round = DesktopPacket(kind: .hello, session: 3, payload: Data([1, 2, 3, 4])).encode()
let decoded = DesktopPacket.decode(round)
check(decoded?.kind == .hello && decoded?.session == 3 && decoded?.payload == Data([1, 2, 3, 4]), "a packet survives the wire header")

let annex = Data([0x00, 0x00, 0x00, 0x01, 0x40, 0x01, 0x00, 0x00, 0x00, 0x01, 0x42, 0x01, 0x00, 0x00, 0x00, 0x01, 0x02, 0xAA])
let hevc = HevcAccessUnit.accessUnit(annex)
check(hevc?.sets.count == 2 && hevc?.sets[0] == Data([0x40, 0x01]) && hevc?.sets[1] == Data([0x42, 0x01]), "an annex keyframe keeps the parameter sets")
check(hevc?.sample == Data([0x00, 0x00, 0x00, 0x02, 0x02, 0xAA]), "an annex slice becomes a length-prefixed sample")
let packedUnit = HevcAccessUnit.accessUnit(packed)
check(packedUnit?.sets == unpacked?.sets && packedUnit?.sample == unpacked?.sample, "a packed hevc payload still unpacks")

let wide = Data(repeating: 0xAB, count: DesktopPacket.shardSize * 2 + 40)
let widePackets = DesktopPacket.protectedVideoPackets(session: 1, frameID: 9, timestamp: 1, width: 16, height: 16, keyframe: true, payload: wide)
check(DesktopPacket.maxDatagram == 1200, "a desktop datagram fits a 1280-byte path")
check(widePackets.allSatisfy { $0.encode().count + DesktopPacket.sealOverhead <= DesktopPacket.maxDatagram }, "a fragment stays inside 1200 bytes")
var wideAssembler = FrameAssembler()
var wideFrame: AssembledFrame?
for packet in widePackets {
    wideFrame = wideAssembler.ingest(packet) ?? wideFrame
}
check(wideFrame?.payload == wide, "shorter fragments still rejoin")

check(DesktopTarget.choose(sessionHost: "100.64.1.8", mdnsHost: "", online: true, computer: true) == "100.64.1.8", "a mesh session address is the desktop target")
check(DesktopTarget.choose(sessionHost: "192.168.1.10,100.64.1.8", mdnsHost: "100.64.9.9", online: true, computer: true) == "192.168.1.10", "a local session address stays ahead of the mesh")
check(DesktopTarget.choose(sessionHost: "", mdnsHost: "192.168.1.20", online: true, computer: true) == "192.168.1.20", "mDNS is the fallback when the session has no host")
check(DesktopTarget.choose(sessionHost: "100.64.1.8", mdnsHost: "192.168.1.20", online: false, computer: true) == nil, "an offline computer is not a desktop target")
check(DesktopTarget.choose(sessionHost: "100.64.1.8", mdnsHost: "", online: true, computer: false) == nil, "a phone is not a desktop target")
check(DesktopTarget.port == 47623, "the desktop listens on the fixed port")
let loopback = DesktopComputer(id: UUID(), name: "Direct", host: "127.0.0.1", online: true, phone: false)
check(DesktopProbeMessage.targets([loopback]).isEmpty, "never probe the viewer's own screen through a TCP bridge")
var bridged = loopback
bridged.directPort = 51023
check(DesktopProbeMessage.targets([bridged]).first?.port == 51023, "probe the peer-specific UDP port")

check(DesktopTarget.admitsWithoutPrompt(known: false, mobile: true, tablet: true, virtual: false), "a trusted tablet joins a shared desktop")
check(!DesktopTarget.admitsWithoutPrompt(known: true, mobile: true, tablet: false, virtual: false), "an ordinary phone still needs desktop consent")
check(DesktopTarget.admitsWithoutPrompt(known: false, mobile: true, tablet: false, virtual: true), "a trusted phone joins a virtual display")
check(!DesktopTarget.admitsWithoutPrompt(known: false, mobile: false, tablet: false, virtual: false), "an unapproved computer still needs consent")

let office = UUID()
let paired = DesktopComputer(id: office, name: "Office", host: "192.168.1.10", online: true, phone: false)
check(DesktopTarget.visible(discovered: [], computers: [paired]).isEmpty, "a paired computer stays hidden until it shares")
let discovered = DesktopPeer(id: office, name: "mdns", host: "100.64.1.8", port: 47623)
let listed = DesktopTarget.visible(discovered: [discovered], computers: [paired])
check(listed.count == 1 && listed[0].name == "Office" && listed[0].host == "192.168.1.10", "a sharing computer keeps its paired name and local address")
let phoneID = UUID()
let phone = DesktopComputer(id: phoneID, name: "Phone", host: "192.168.1.11", online: true, phone: true)
let phonePeer = DesktopPeer(id: phoneID, name: "Phone", host: "192.168.1.11", port: 47623)
check(DesktopTarget.visible(discovered: [phonePeer], computers: [phone]).isEmpty, "a phone is not listed even when it advertises")
let stranger = DesktopPeer(id: UUID(), name: "Stranger", host: "192.168.1.40", port: 47623)
check(DesktopTarget.visible(discovered: [stranger], computers: [paired]).isEmpty, "a computer that is sharing stays hidden until it is trusted")

// Over Tailscale no mDNS arrives, so the viewer probes the file-session address.
let meshID = UUID()
let mesh = DesktopComputer(id: meshID, name: "Gaming PC", host: "100.64.1.8", online: true, phone: false)
let targets = DesktopProbeMessage.targets([mesh, phone, DesktopComputer(id: UUID(), name: "Off", host: "100.64.1.9", online: false, phone: false)])
check(targets.count == 1 && targets[0].id == meshID && targets[0].host == "100.64.1.8", "only an online computer with an address is probed")
check(DesktopProbeMessage.targets([DesktopComputer(id: meshID, name: "Two", host: "192.168.1.10, 100.64.1.8", online: true, phone: false)]).count == 2, "every known address is probed")
let key = Data(repeating: 4, count: 65)
let request = DesktopProbeMessage.request(id: office, publicKey: key)
check(request.count == 101 && String(data: request.prefix(36), encoding: .utf8) == office.uuidString, "a probe carries the id and key as a hello does")
let reply = DesktopProbeMessage.answer(DesktopProbeMessage.reply(id: meshID, mode: "display"))
check(reply?.id == meshID && reply?.mode == "display", "the answer carries the host id and mode")
check(DesktopProbeMessage.answer(DesktopProbeMessage.reply(id: meshID, mode: ""))?.mode == "", "a shared screen answers with an empty mode")
check(DesktopProbeMessage.answer(Data("short".utf8)) == nil, "a broken answer is dropped")
let probedPeer = DesktopPeer(id: meshID, name: "", host: "100.64.1.8", port: 47623)
let viaProbe = DesktopTarget.visible(discovered: DesktopProbeMessage.merge(discovered: [], probed: [probedPeer]), computers: [mesh])
check(viaProbe.count == 1 && viaProbe[0].name == "Gaming PC" && viaProbe[0].host == "100.64.1.8", "a computer found by probe is listed with its paired name")
check(DesktopProbeMessage.merge(discovered: [discovered], probed: [DesktopPeer(id: office, name: "", host: "100.64.1.8", port: 47623)]).count == 1, "mDNS and a probe do not list one computer twice")
let probePacket = DesktopPacket.decode(DesktopPacket(kind: .probe, payload: request).encode())
check(probePacket?.kind == .probe && probePacket?.payload == request, "a probe packet survives the wire")
check(DesktopPacketKind.probe.rawValue == 14 && DesktopPacketKind.present.rawValue == 15, "probe kinds match Windows and Linux")

let mainDisplay = DesktopDisplay(id: 1, name: "Display 1 · main", width: 1920, height: 1080, primary: true)
let sideDisplay = DesktopDisplay(id: 2, name: "Display 2", width: 2560, height: 1440, primary: false)
check(DesktopDisplays.choose([mainDisplay, sideDisplay], id: 2)?.id == 2, "the selected monitor is the one that is shared")
check(DesktopDisplays.choose([mainDisplay, sideDisplay], id: 9)?.id == 1, "an unknown monitor falls back to the main display")
check(DesktopDisplays.choose([], id: 1) == nil, "no monitor is chosen when none are attached")

let fullHD = DesktopResolutions.choices(width: 1920, height: 1080)
check(fullHD.first?.width == 1280 && fullHD.first?.height == 720, "720p is the smallest size on a full HD screen")
check(fullHD.last?.width == 1920 && fullHD.last?.height == 1080, "a full HD screen cannot offer more than itself")
check(!fullHD.contains { $0.width == 2560 }, "a full HD screen does not offer 2K")

let quadHD = DesktopResolutions.choices(width: 2560, height: 1440)
check(quadHD.last?.width == 2560 && quadHD.last?.height == 1440, "a 2K screen tops out at 2K")
check(quadHD.contains { $0.width == 1920 && $0.height == 1080 }, "a 2K screen can drop to 1080p")
check(!quadHD.contains { $0.width == 3840 }, "a 2K screen does not offer 4K")

let wideMac = DesktopResolutions.choices(width: 1920, height: 1200)
check(wideMac.contains { $0.width == 1280 && $0.height == 800 }, "a 16:10 Mac keeps 720p at 1280×800")
check(wideMac.last?.width == 1920 && wideMac.last?.height == 1200, "a 16:10 Mac tops out at the panel")
check(!wideMac.contains { $0.height == 1080 }, "a 16:10 Mac is not cropped to 16:9")

let retina = DesktopResolutions.choices(width: 3024, height: 1964)
check(retina.contains { $0.width == 1280 && $0.height == 800 }, "a Mac panel uses the 16:10 720p size")
check(retina.contains { $0.width == 1920 && $0.height == 1200 }, "a Mac panel uses the 16:10 1080p size")
check(retina.contains { $0.width == 2560 && $0.height == 1600 }, "a Mac panel uses the 16:10 2K size")
check(retina.last?.width == 3024 && retina.last?.height == 1964, "a taller Mac panel stays its own maximum")
check(!retina.contains { $0.height == 1080 || $0.height == 1246 }, "a Mac panel is not given a stretched or 16:9 frame")

let fourK = DesktopResolutions.choices(width: 3840, height: 2160)
check(fourK.contains { $0.width == 3840 && $0.height == 2160 }, "a 4K screen can stay at 4K")
check(fourK.first?.height == 720, "4K still offers 720p")
check(DesktopResolutions.choices(width: 800, height: 600).count == 1, "a screen below 720p offers only itself")
check(DesktopResolutions.choose(fullHD, width: 1280, height: 720)?.height == 720, "the selected size is kept when it fits")
check(DesktopResolutions.choose(fullHD, width: 2560, height: 1440)?.width == 1920, "a size larger than the screen falls back to the screen")

var meter = FrameRateMeter()
check(meter.advance(0) == nil, "the first frame opens the window")
for _ in 1..<59 {
    check(meter.advance(0) == nil, "frames inside the second stay quiet")
}
check(meter.advance(1000) == 60, "60 frames in 1000 ms are 60 fps")
check(meter.advance(1500) == nil, "a frame inside the next second stays quiet")
check(meter.advance(2000) == 2, "the next second counts only its own frames")

check(DesktopExitKey.matches(keyCode: 0x02, flags: [.control, .option, .shift]), "Control-Option-Shift-D leaves full screen")
check(DesktopExitKey.matches(keyCode: 0x02, flags: [.control, .option, .shift, .capsLock]), "Caps Lock does not block leaving")
check(!DesktopExitKey.matches(keyCode: 0x02, flags: [.control, .option, .shift, .command]), "Command added is sent on instead")
check(!DesktopExitKey.matches(keyCode: 0x02, flags: [.control, .shift]), "Option is needed")
check(!DesktopExitKey.matches(keyCode: 0x03, flags: [.control, .option, .shift]), "another key does not leave")

// The handshake, against a host fed by hand on loopback ports. A fake core: a key only for trusted devices.
do {
    let hostSocket = try DesktopSocket()
    let hostPort = try hostSocket.bind()
    let hostAddress = DesktopSocket.address(host: "127.0.0.1", port: hostPort)!
    let host = DesktopHost(socket: hostSocket)
    let device = UUID()
    let rotating = UUID()
    let stranger = UUID()
    var trustedNow: Set<UUID> = [device]
    let pairKey = Data(repeating: 9, count: 32)
    func coreKey(_ id: UUID, _ context: Data) -> Data? {
        trustedNow.contains(id) ? Data(SHA256.hash(data: pairKey + context)) : nil
    }
    host.resolve = { $0 == rotating ? device : $0 }
    host.setIdentity(publicKey: nil, agree: { coreKey($0, $1) })
    let allowFile = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-allow-\(UUID()).txt")
    try "ip 192.168.1.5\nid \(device.uuidString.lowercased())\n".write(to: allowFile, atomically: true, encoding: .utf8)
    host.allowed = DesktopAllow(url: allowFile)
    check(host.allowed.known(device), "an allowed id is read")
    check(!((try? String(contentsOf: allowFile, encoding: .utf8)) ?? "").contains("ip "), "an address line of an older build is dropped")

    let viewer = try DesktopSocket()
    _ = try viewer.bind()
    let attacker = try DesktopSocket()
    _ = try attacker.bind()
    func pump() {
        if let (packet, from) = hostSocket.receive() { host.receive(packet, from: from) }
    }
    func hello(_ id: UUID, _ nonce: Data, from socket: DesktopSocket) -> DesktopPacket? {
        socket.send(DesktopPacket(kind: .hello, payload: DesktopHandshake.hello(id: id, nonce: nonce)), to: hostAddress)
        pump()
        return socket.receive()?.0
    }

    let refused = hello(stranger, DesktopHandshake.nonce(), from: viewer)
    check(refused?.kind == .reject, "a hello from a device that is not trusted hears reject")

    let viewerNonce = DesktopHandshake.nonce()
    let helloPacket = DesktopPacket(kind: .hello, payload: DesktopHandshake.hello(id: rotating, nonce: viewerNonce))
    viewer.send(helloPacket, to: hostAddress)
    pump()
    let challenge = viewer.receive()?.0
    check(challenge?.kind == .challenge && challenge?.payload.count == 16 && challenge?.session != 0, "a trusted hello gets a challenge with the host's nonce")
    check(host.currentViewer == nil, "a challenge changes nothing on the host")
    let key = coreKey(device, DesktopHandshake.context(viewer: viewerNonce, host: challenge!.payload))!

    let wrong = DesktopGuard.protect(DesktopPacket(kind: .answer, session: challenge!.session), key: Data(repeating: 1, count: 32))
    viewer.send(wrong, to: hostAddress)
    pump()
    check(viewer.receive() == nil && host.currentViewer == nil, "an answer sealed with another key is ignored")

    viewer.send(DesktopGuard.protect(DesktopPacket(kind: .answer, session: challenge!.session), key: key), to: hostAddress)
    pump()
    let accept = viewer.receive()?.0
    check(accept?.kind == .accept && accept?.session == challenge!.session, "the right answer from an allowed viewer is accepted")
    check(accept.flatMap { DesktopGuard.reveal($0, key: key) } != nil, "the accept is sealed with the session key")
    check(host.currentViewer == device, "the viewer holds the screen")

    // Someone who recorded the hello sends it again from another address and cannot answer.
    attacker.send(helloPacket, to: hostAddress)
    pump()
    let stolen = attacker.receive()?.0
    check(stolen?.kind == .challenge, "a replayed hello only gets a challenge")
    let replayedKey = coreKey(device, DesktopHandshake.context(viewer: viewerNonce, host: Data(repeating: 0, count: 16)))!
    attacker.send(DesktopGuard.protect(DesktopPacket(kind: .answer, session: stolen!.session), key: replayedKey), to: hostAddress)
    pump()
    check(attacker.receive() == nil, "a guessed answer opens nothing")
    viewer.send(DesktopGuard.protect(DesktopPacket(kind: .keepalive, session: challenge!.session), key: key), to: hostAddress)
    pump()
    let alive = viewer.receive()?.0
    check(alive?.kind == .keepalive && alive.flatMap { DesktopGuard.reveal($0, key: key) } != nil, "the viewer keeps the screen and its key after the replay")
    viewer.send(DesktopGuard.protect(DesktopPacket(kind: .keepalive, session: challenge!.session &+ 1), key: key), to: hostAddress)
    pump()
    check(viewer.receive() == nil, "a packet for another session is dropped")
    let other = DesktopGuard.protect(DesktopPacket(kind: .keepalive, session: challenge!.session), key: coreKey(device, Data("old session".utf8))!)
    viewer.send(other, to: hostAddress)
    pump()
    check(viewer.receive() == nil, "a packet sealed with the key of another session is dropped")

    trustedNow = []
    host.keepTrusted([])
    let ended = viewer.receive()?.0
    check(ended?.kind == .reject && host.currentViewer == nil, "a viewer that is blocked or removed loses the screen at once")
    check(!host.allowed.known(device), "and is forgotten")
    check(hello(rotating, DesktopHandshake.nonce(), from: viewer)?.kind == .reject, "its next hello hears reject")

    trustedNow = [device]
    host.allowed.remember(device)
    let again = DesktopHandshake.nonce()
    let second = hello(rotating, again, from: viewer)!
    let secondKey = coreKey(device, DesktopHandshake.context(viewer: again, host: second.payload))!
    check(secondKey != key, "each session has its own key")
    viewer.send(DesktopGuard.protect(DesktopPacket(kind: .answer, session: second.session), key: secondKey), to: hostAddress)
    pump()
    check(viewer.receive()?.0.kind == .accept, "the trusted viewer comes back")
    host.viewerTimeout = 0.2
    Thread.sleep(forTimeInterval: 0.3)
    host.dropSilentViewer()
    check(viewer.receive()?.0.kind == .reject && host.currentViewer == nil, "a viewer silent past the timeout is let go")
    try? FileManager.default.removeItem(at: allowFile)
    for socket in [hostSocket, viewer, attacker] { socket.close() }
} catch {
    check(false, "loopback sockets: \(error)")
}

// The real viewer against the real host on loopback.
do {
    let hostSocket = try DesktopSocket()
    let hostPort = try hostSocket.bind()
    let host = DesktopHost(socket: hostSocket)
    let viewerDevice = UUID()
    let hostDevice = UUID()
    let rotating = UUID()
    let pairKey = Data(repeating: 5, count: 32)
    host.resolve = { $0 == rotating ? viewerDevice : $0 }
    host.setIdentity(publicKey: nil, agree: { id, context in id == viewerDevice ? Data(SHA256.hash(data: pairKey + context)) : nil })
    let allowFile = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-allow-\(UUID()).txt")
    host.allowed = DesktopAllow(url: allowFile)
    host.allowed.remember(viewerDevice)
    let pumping = PumpFlag()
    let pump = Thread {
        while pumping.on {
            if let (packet, from) = hostSocket.receive() { host.receive(packet, from: from) }
        }
    }
    pump.start()
    let viewer = DesktopViewer()
    viewer.localID = rotating
    viewer.setIdentity(publicKey: nil, agree: { id, context in id == hostDevice ? Data(SHA256.hash(data: pairKey + context)) : nil })
    try viewer.open(host: "127.0.0.1", port: hostPort, remoteID: hostDevice)
    var connected = false
    for _ in 0..<60 {
        Thread.sleep(forTimeInterval: 0.1)
        if host.currentViewer == viewerDevice { connected = true; break }
    }
    check(connected, "a real viewer gets the screen of a real host")
    Thread.sleep(forTimeInterval: 2.5)
    check(viewer.hasRecentTraffic(within: 2000), "the keepalive is answered")
    viewer.close()
    pumping.on = false
    try? FileManager.default.removeItem(at: allowFile)
}

// A sealed click or key recorded on the LAN is refused when sent again, however much later it comes.
do {
    var window = InputWindow()
    check(window.accept(1), "the first input is applied")
    check(!window.accept(1), "the same input again is refused")
    for sequence in UInt32(2)...UInt32(200) { _ = window.accept(sequence) }
    check(!window.accept(1), "an input older than the window is refused")
    check(!window.accept(50), "an input from before the last 128 is refused")
    check(!window.accept(150), "a repeat inside the window is refused")
    check(window.accept(201), "the next input is applied")
    var gaps = InputWindow()
    check(gaps.accept(10), "the first input of a session is applied")
    check(gaps.accept(14), "a later input is applied")
    check(gaps.accept(12), "an input that arrived out of order is applied once")
    check(!gaps.accept(12), "and only once")
    var wrap = InputWindow()
    check(wrap.accept(UInt32.max - 1), "an input near the top of the counter is applied")
    check(wrap.accept(3), "the counter wraps")
    check(!wrap.accept(UInt32.max - 1), "a repeat across the wrap is refused")
    wrap.reset()
    check(wrap.accept(UInt32.max - 1), "a new session starts a new window")
}

// Random and damaged packets, as anyone on the LAN can send them: every reader of NXRD bytes gives up without
// trapping, also on a Data slice that does not start at index 0. The seed is fixed, so a failure repeats.
struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(max(bound, 1))) }
    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) } }
}

/// A valid packet with a few bytes changed, cut short, or grown; or plain noise.
func damaged(_ seeds: [Data], _ random: inout SplitMix) -> Data {
    if random.below(8) == 0 { return Data(random.bytes(random.below(1300))) }
    var bytes = [UInt8](seeds[random.below(seeds.count)])
    for _ in 0..<(1 + random.below(4)) where !bytes.isEmpty {
        bytes[random.below(bytes.count)] = UInt8(truncatingIfNeeded: random.next())
    }
    switch random.below(4) {
    case 0: bytes = Array(bytes.prefix(random.below(bytes.count + 1)))
    case 1: bytes += random.bytes(random.below(64))
    default: break
    }
    return Data(bytes)
}

/// The same bytes behind a prefix that is dropped again, so the Data starts past index 0.
func sliced(_ data: Data, _ random: inout SplitMix) -> Data {
    let lead = Data(random.bytes(1 + random.below(7)))
    return (lead + data).dropFirst(lead.count)
}

do {
    var random = SplitMix(state: 0x4E58_5244)
    let key = Data(repeating: 5, count: 32)
    let rotating = UUID()
    var seeds: [Data] = DesktopPacket.protectedVideoPackets(session: 3, frameID: 1, timestamp: 1, width: 64, height: 64, keyframe: true, payload: Data(random.bytes(4000))).map { $0.encode() }
    seeds.append(DesktopPacket(kind: .hello, payload: DesktopHandshake.hello(id: rotating, nonce: DesktopHandshake.nonce())).encode())
    seeds.append(DesktopPacket(kind: .present, payload: DesktopProbeMessage.reply(id: rotating, mode: "display")).encode())
    seeds.append(DesktopPacket(kind: .probe, payload: DesktopProbeMessage.request(id: rotating, publicKey: Data(random.bytes(65)))).encode())
    seeds.append(DesktopGuard.protect(DesktopPacket(kind: .keepalive, session: 3), key: key).encode())
    seeds.append(DesktopGuard.protect(DesktopPacket(kind: .mouseMove, session: 3, payload: Data(random.bytes(12))), key: key).encode())
    let unit = VideoPayload.pack(parameterSets: [Data([0, 0, 0, 1, 0x40, 1, 2])], sample: Data([0, 0, 0, 1, 0x26, 1, 9, 9]))
    var assembler = FrameAssembler()
    var opened = 0
    for round in 0..<60_000 {
        var data = damaged(seeds, &random)
        if round % 3 == 0 { data = sliced(data, &random) }
        _ = UdpSeal.open(key: key, extra: Data(data.prefix(28)), sealed: data)
        _ = DesktopHandshake.readHello(data)
        _ = DesktopProbeMessage.answer(data)
        _ = VideoPayload.unpack(round % 2 == 0 ? data : sliced(unit, &random))
        _ = HevcAccessUnit.accessUnit(data)
        guard let packet = DesktopPacket.decode(data) else { continue }
        opened += 1
        _ = DesktopGuard.reveal(packet, key: key)
        _ = DesktopHandshake.readHello(packet.payload)
        _ = DesktopProbeMessage.answer(packet.payload)
        if let frame = assembler.ingest(packet) {
            check(frame.payload.count <= Int(packet.fragmentCount) * DesktopPacket.maxDatagram, "an assembled frame is never larger than its fragments")
        }
    }
    check(opened > 1000, "the damaged packets reach the readers behind the header")

    // A host that shares takes the same noise from a stranger and lets nobody in.
    let hostSocket = try DesktopSocket()
    let hostPort = try hostSocket.bind()
    let host = DesktopHost(socket: hostSocket)
    host.resolve = { $0 }
    host.setIdentity(publicKey: nil, agree: { _, _ in nil })
    let stranger = try DesktopSocket()
    let strangerPort = try stranger.bind()
    let from = DesktopSocket.address(host: "127.0.0.1", port: strangerPort)!
    for _ in 0..<5_000 {
        if let packet = DesktopPacket.decode(damaged(seeds, &random)) { host.receive(packet, from: from) }
    }
    check(host.currentViewer == nil, "noise from a stranger never makes a viewer")
    _ = hostPort
    for socket in [hostSocket, stranger] { socket.close() }
} catch {
    check(false, "noise test sockets: \(error)")
}

print("remote desktop packet tests passed")

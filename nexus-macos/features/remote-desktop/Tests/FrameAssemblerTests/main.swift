import AppKit
import CoreGraphics
import Foundation
import NexusRemoteDesktop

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
check(assembled?.isPicture == false, "a video frame is not a still picture")

let picture = DesktopPacket.videoPackets(session: 7, frameID: 3, timestamp: 30, width: 16, height: 16, keyframe: false, picture: true, payload: Data([0xFF, 0xD8, 0xFF, 0xD9]))
var pictureAssembler = FrameAssembler()
var pictureFrame: AssembledFrame?
for packet in picture {
    pictureFrame = pictureAssembler.ingest(packet) ?? pictureFrame
}
check(pictureFrame?.isPicture == true && pictureFrame?.payload == Data([0xFF, 0xD8, 0xFF, 0xD9]), "a picture frame rejoins")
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

print("remote desktop packet tests passed")

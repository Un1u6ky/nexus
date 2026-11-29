import Foundation
import NexusSharedPointer

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let local = PointerSpot(remote: false, x: 99, y: 10)
let entered = PointerEdge.step(local, dx: 1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(entered == .entered(PointerSpot(remote: true, x: 0, y: 20)), "the pointer continues on the computer to the right from the middle")

let jumped = PointerEdge.step(local, dx: 5, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(jumped == .entered(PointerSpot(remote: true, x: 4, y: 20)), "a fast move keeps the distance past the edge")

let fromLeft = PointerEdge.step(PointerSpot(remote: false, x: 0, y: 10), dx: -1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(fromLeft == .entered(PointerSpot(remote: true, x: 79, y: 20)), "moving off the left edge appears on the right of the other screen")

let back = PointerEdge.step(PointerSpot(remote: true, x: 0, y: 10), dx: -1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(back == .returned(PointerSpot(remote: false, x: 99, y: 25)), "the left edge of the other screen comes home on the right")

let backFromRight = PointerEdge.step(PointerSpot(remote: true, x: 79, y: 10), dx: 1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40, homeRight: true)
check(backFromRight == .returned(PointerSpot(remote: false, x: 0, y: 25)), "the right edge of the other screen comes home on the left")

let heldRight = PointerEdge.step(PointerSpot(remote: true, x: 79, y: 10), dx: 1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(heldRight == .remote(PointerSpot(remote: true, x: 79, y: 10)), "the far edge holds the pointer after a right-edge crossing")

let heldLeft = PointerEdge.step(PointerSpot(remote: true, x: 0, y: 10), dx: -1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40, homeRight: true)
check(heldLeft == .remote(PointerSpot(remote: true, x: 0, y: 10)), "the far edge holds the pointer after a left-edge crossing")

let held = PointerEdge.step(PointerSpot(remote: true, x: 10, y: 10), dx: 3, dy: -100, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(held == .remote(PointerSpot(remote: true, x: 13, y: 0)), "the pointer stays on the other screen until it crosses back")

let mainScreen = PointerEdge.step(PointerSpot(remote: false, x: 2559, y: 1260), dx: 1, dy: 0, localWidth: 2560, localHeight: 1440, remoteWidth: 1920, remoteHeight: 1440)
check(mainScreen == .entered(PointerSpot(remote: true, x: 0, y: 720)), "the pointer lands at the middle of the main screen, not a taller desktop")

let id = UUID()
let packet = PointerPacket(kind: .button, id: id, x: 4, y: 9, width: 80, height: 40, button: 1, down: false, scroll: -3)
check(PointerPacket.decode(packet.encode()) == packet, "a pointer packet survives the wire")

check(PointerStatus.text(name: "Mac", announced: false, heard: false) == "Mac has shared pointer turned off.", "a missing pointer record stays off")
check(PointerStatus.text(name: "Mac", announced: true, heard: false) == "Mac is on. Waiting for its screen size.", "a pointer record waits for the screen size")
check(PointerStatus.text(name: "Mac", announced: false, heard: true).contains("opposite side of Mac"), "a hello is enough to cross")

let owner = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
let other = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
var ownerKey = Data(count: 32)
var otherKey = Data(count: 32)
otherKey[0] = 1
let move = PointerPacket(kind: .move, id: owner, x: 3, y: 4)
let keys = [owner: ownerKey, other: otherKey]
var counter = PointerCounter()
var replay = PointerReplay()
let forged = PointerPacket.seal(move, key: otherKey, counter: counter.next())
let real = PointerPacket.seal(move, key: ownerKey, counter: counter.next())
check(forged != nil && PointerPacket.openMatching(forged!, keys: keys, replay: &replay) == nil, "a packet sealed with another device's key is dropped")
check(real != nil && PointerPacket.openMatching(real!, keys: keys, replay: &replay) == move, "a packet opens only with its own device key")
check(PointerPacket.openMatching(real!, keys: keys, replay: &replay) == nil, "the same sealed packet a second time is dropped")
let later = PointerPacket.seal(move, key: ownerKey, counter: counter.next())
check(later != nil && PointerPacket.openMatching(later!, keys: keys, replay: &replay) == move, "the next packet with a higher counter is taken")
let earlier = PointerPacket.seal(move, key: ownerKey, counter: 1)
check(earlier != nil && PointerPacket.openMatching(earlier!, keys: keys, replay: &replay) == nil, "a recorded older packet is dropped")
var restarted = PointerCounter()
let afterRestart = PointerPacket.seal(move, key: ownerKey, counter: restarted.next(now: Date().addingTimeInterval(1)))
check(afterRestart != nil && PointerPacket.openMatching(afterRestart!, keys: keys, replay: &replay) == move, "a sender that restarted keeps counting up")
var ticking = PointerCounter()
let frozen = Date()
let one = ticking.next(now: frozen)
check(ticking.next(now: frozen) > one && ticking.next(now: frozen.addingTimeInterval(-60)) > one, "the counter grows even when the clock stands or goes back")
let nonce = Data((0..<16).map { UInt8($0) })
let announcement = PointerAnnouncement.make(id: owner, width: 1920, height: 1080, nonce: nonce)
let heard = PointerAnnouncement.read(announcement)
check(announcement.count == 41 && heard?.id == owner && heard?.width == 1920 && heard?.height == 1080 && heard?.nonce == nonce, "an announcement carries the id, the screen, and the nonce, and no key")
var old = Data(count: 90)
old.replaceSubrange(0..<4, with: Data("NXSK".utf8))
old[4] = 1
check(PointerAnnouncement.read(old) == nil, "an announcement of the old version is not read")

let neighbor = UUID()
let carried = PointerDrag.offer(entered: true, buttonDown: true, paths: ["/tmp/note.txt"], neighbor: neighbor)
check(carried?.id == neighbor && carried?.paths == ["/tmp/note.txt"], "a crossing with a held file sends once to that computer")
check(PointerDrag.offer(entered: true, buttonDown: true, paths: [], neighbor: neighbor) == nil, "a crossing without a file sends nothing")
check(PointerDrag.offer(entered: false, buttonDown: true, paths: ["/tmp/note.txt"], neighbor: neighbor) == nil, "a move that stays on this screen sends nothing")
let commandSpace = PointerKeys.macWire(keyCode: 0x31, modifiers: 8)
check(commandSpace.code == PointerKeys.language && commandSpace.modifiers == 0, "Command+Space leaves as the globe key")
let shiftOption = PointerKeys.macWire(keyCode: 0x38, modifiers: 1 | 4)
check(shiftOption.code == PointerKeys.language, "Shift+Option leaves as the globe key")
let letter = PointerKeys.macWire(keyCode: 0x00, modifiers: 1)
check(letter.code == 0x00 && letter.modifiers == 1, "a shifted letter keeps its key code")

let windows = UUID()
var plan = PointerDropPlan()
check(plan.held(by: windows, now: 0) == nil, "a held button waits for the files")
check(plan.ready(from: windows, paths: ["/s/a.txt"], now: 1) == .start(["/s/a.txt"]), "the files start a drag while the button is held")
check(plan.released(by: windows) == .drop, "the button coming up drops the files")
check(plan.released(by: windows) == nil, "the repeated button up does nothing more")

plan = PointerDropPlan()
_ = plan.held(by: windows, now: 0)
_ = plan.ready(from: windows, paths: ["/s/a.txt"], now: 1)
check(plan.left(to: windows) == .cancel, "going back before the drop cancels the drag")

plan = PointerDropPlan()
_ = plan.held(by: windows, now: 0)
check(plan.released(by: windows) == nil, "an early release waits for the files")
check(plan.ready(from: windows, paths: ["/s/big.mov"], now: 9) == .save(["/s/big.mov"]), "files after an early release are kept")

plan = PointerDropPlan()
_ = plan.held(by: windows, now: 0)
check(plan.left(to: windows) == nil, "going back before the files arrive starts nothing")
check(plan.ready(from: windows, paths: ["/s/a.txt"], now: 1) == nil, "files of an abandoned drag are not dropped")
check(plan.held(by: windows, now: 9) == nil, "stale early files are forgotten")

plan = PointerDropPlan()
check(plan.ready(from: windows, paths: ["/s/a.txt"], now: 0) == nil, "files before the pointer wait")
check(plan.held(by: windows, now: 1) == .start(["/s/a.txt"]), "a pointer right after the files starts the drag")

// Random and damaged NXSK and NXSE packets, as anyone on the LAN can send them to UDP 47621: the readers give up
// without trapping, also on a Data slice that does not start at index 0. The seed is fixed, so a failure repeats.
do {
    var state: UInt64 = 0x4E58_5345
    func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    func below(_ bound: Int) -> Int { Int(next() % UInt64(max(bound, 1))) }
    func noise(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) } }
    let sender = UUID()
    let key = Data(repeating: 3, count: 32)
    var seeds = [
        PointerAnnouncement.make(id: sender, width: 2560, height: 1440, nonce: Data(noise(16))),
        PointerPacket(kind: .move, id: sender, x: 10, y: 20, width: 100, height: 100).encode(),
    ]
    for counter in 1...4 {
        seeds.append(PointerPacket.seal(PointerPacket(kind: .move, id: sender, x: counter, y: 1, width: 10, height: 10), key: key, counter: UInt64(counter))!)
    }
    var replay = PointerReplay()
    var taken = 0
    for round in 0..<40_000 {
        var bytes = below(8) == 0 ? noise(below(200)) : [UInt8](seeds[below(seeds.count)])
        for _ in 0..<(below(3)) where !bytes.isEmpty { bytes[below(bytes.count)] = UInt8(truncatingIfNeeded: next()) }
        if below(4) == 0 { bytes = Array(bytes.prefix(below(bytes.count + 1))) }
        var data = Data(bytes)
        if round % 3 == 0 {
            let lead = Data(noise(1 + below(7)))
            data = (lead + data).dropFirst(lead.count)
        }
        _ = PointerAnnouncement.read(data)
        _ = PointerPacket.decode(data)
        if PointerPacket.openMatching(data, keys: [sender: key], replay: &replay) != nil { taken += 1 }
    }
    check(taken <= 4, "a damaged or replayed sealed packet is never taken: \(taken)")
}


check(PointerSide.automatic.allows(leftEdge: true) && PointerSide.automatic.allows(leftEdge: false), "automatic lets the pointer leave by either side")
check(PointerSide.left.allows(leftEdge: true) && !PointerSide.left.allows(leftEdge: false), "a computer on the left takes the pointer only from the left edge")
check(PointerSide.right.allows(leftEdge: false) && !PointerSide.right.allows(leftEdge: true), "a computer on the right takes the pointer only from the right edge")
check(PointerSide(rawValue: "left") == .left && PointerSide(rawValue: "middle") == nil, "the stored side reads back, an unknown one does not")
check(PointerSide.left.mirrored == .right && PointerSide.right.mirrored == .left && PointerSide.automatic.mirrored == .automatic, "a computer on the left sees this one on its right")
let chosen = PointerPlace(side: .left, stamp: 1_796_000_000)
check(chosen.heard(side: .left, stamp: 1_796_000_100) == PointerPlace(side: .right, stamp: 1_796_000_100), "a later choice on the other computer is taken, mirrored")
check(chosen.heard(side: .right, stamp: 1_796_000_000) == nil && chosen.heard(side: .right, stamp: 5) == nil, "an older or equal choice there leaves ours")
check(PointerPlace(side: .automatic, stamp: 0).heard(side: .right, stamp: 1) == PointerPlace(side: .left, stamp: 1), "a computer nobody placed takes the other one's choice")
print("shared pointer tests passed")

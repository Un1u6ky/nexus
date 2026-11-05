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
let forged = PointerPacket.seal(move, key: otherKey)
let real = PointerPacket.seal(move, key: ownerKey)
check(forged != nil && PointerPacket.openMatching(forged!, keys: keys) == nil, "a packet sealed with another device's key is dropped")
check(real != nil && PointerPacket.openMatching(real!, keys: keys) == move, "a packet opens only with its own device key")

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

print("shared pointer tests passed")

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
check(entered == .entered(PointerSpot(remote: true, x: 0, y: 10)), "the pointer continues on the computer to the right")

let jumped = PointerEdge.step(local, dx: 5, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(jumped == .entered(PointerSpot(remote: true, x: 4, y: 10)), "a fast move keeps the distance past the edge")

let back = PointerEdge.step(PointerSpot(remote: true, x: 0, y: 10), dx: -1, dy: 0, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(back == .returned(PointerSpot(remote: false, x: 98, y: 10)), "the left edge of the other screen comes home")

let held = PointerEdge.step(PointerSpot(remote: true, x: 10, y: 10), dx: 3, dy: -100, localWidth: 100, localHeight: 50, remoteWidth: 80, remoteHeight: 40)
check(held == .remote(PointerSpot(remote: true, x: 13, y: 0)), "the pointer stays on the other screen until it crosses back")

let id = UUID()
let packet = PointerPacket(kind: .button, id: id, x: 4, y: 9, width: 80, height: 40, button: 1, down: false, scroll: -3)
check(PointerPacket.decode(packet.encode()) == packet, "a pointer packet survives the wire")

print("shared pointer tests passed")

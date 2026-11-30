import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusPresence

check(PresenceRule.state(locked: true, idleSeconds: 0) == .locked, "a locked Mac is locked")
check(PresenceRule.state(locked: false, idleSeconds: 10) == .active, "a Mac in use is active")
check(PresenceRule.state(locked: false, idleSeconds: 301) == .idle, "five minutes without input is idle")
var book = PresenceBook()
let id = UUID()
book.receive(FeatureWire.encode(PresenceState(state: .background, since: 1)) ?? "", from: id)
check(book.label(for: id) == "In background", "a phone in the background says so")
book.receive("{\"feature\":\"presence\",\"kind\":\"state\",\"state\":\"asleep\",\"since\":1}", from: id)
check(book.label(for: id) == "In background", "an unknown state keeps the last one")
var watch = AwayWatch()
let start = Date(timeIntervalSince1970: 1_000)
check(!watch.shouldLock(now: start.addingTimeInterval(600), idle: 600, locked: false), "a phone never heard does not lock the Mac")
watch.heard(rssi: -55, at: start)
check(!watch.shouldLock(now: start.addingTimeInterval(10), idle: 600, locked: false), "a near phone keeps the Mac open")
check(!watch.shouldLock(now: start.addingTimeInterval(60), idle: 5, locked: false), "a Mac in use never locks")
check(watch.shouldLock(now: start.addingTimeInterval(60), idle: 60, locked: false), "a phone not heard for 45 s locks an idle Mac")
check(!watch.shouldLock(now: start.addingTimeInterval(60), idle: 60, locked: true), "a locked Mac is not locked again")
watch.locked()
check(!watch.shouldLock(now: start.addingTimeInterval(600), idle: 600, locked: false), "after locking it waits for the phone again")
var far = AwayWatch()
for second in 0..<40 { far.heard(rssi: -95, at: start.addingTimeInterval(Double(second))) }
check(far.shouldLock(now: start.addingTimeInterval(40), idle: 60, locked: false), "a weak signal for 25 s locks")
var near = AwayWatch()
for second in 0..<40 { near.heard(rssi: second % 2 == 0 ? -60 : -70, at: start.addingTimeInterval(Double(second))) }
check(!near.shouldLock(now: start.addingTimeInterval(40), idle: 60, locked: false), "a steady near signal keeps the Mac open")
var restart = AwayWatch()
restart.heard(rssi: -90, at: start)
restart.heard(rssi: -50, at: start.addingTimeInterval(60))
check(restart.signal == -50, "after a pause the average starts again")
var placed = PresenceState(state: .active, since: 1)
check(FeatureWire.encode(placed).map { !$0.contains("pointer") } ?? false, "a presence without a place says nothing of the pointer")
placed.pointerSide = "left"
placed.pointerStamp = 1_796_000_000
let placedJSON = FeatureWire.encode(placed) ?? ""
let placedBack = FeatureWire.decode(PresenceState.self, placedJSON)
check(placedBack?.pointerSide == "left" && placedBack?.pointerStamp == 1_796_000_000, "the pointer's place rides in the presence message")
check(FeatureWire.decode(PresenceState.self, #"{"feature":"presence","kind":"state","state":"idle","since":2}"#)?.pointerSide == nil, "an older presence has no place")

let sent = Date(timeIntervalSince1970: 1_000)
check(PresenceRule.answers(lastSent: nil, now: sent), "a device never told hears this computer's state back")
check(!PresenceRule.answers(lastSent: sent, now: sent.addingTimeInterval(5)), "an answer right after a send is not answered again")
check(PresenceRule.answers(lastSent: sent, now: sent.addingTimeInterval(31)), "after half a minute the state goes back again")
print("presence tests passed")

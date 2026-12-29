import CoreAudio
import Foundation
import NexusFindDevice

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let samples = FindTone.samples
check(samples.count == 48_000 * 20, "the find sound lasts 20 seconds")
let pulse = samples[48_000 / 100]
check(pulse != 0 && abs(pulse) <= 1, "each chirp is an audible tone inside the speaker range")
check(samples[48_000 * 4 / 10] == 0, "the gaps between chirps are silent")
let peer = FindPeer(id: UUID(), name: "iPhone")
check(peer.name == "iPhone", "a device to find keeps the name shown on screen")

let monitor = FindTone.Output(id: 91, transport: kAudioDeviceTransportTypeHDMI, name: "Mi Monitor")
let speakers = FindTone.Output(id: 79, transport: kAudioDeviceTransportTypeBuiltIn, name: "MacBook Pro Speakers")
let virtual = FindTone.Output(id: 5, transport: kAudioDeviceTransportTypeVirtual, name: "BlackHole")
check(FindTone.pick([monitor, speakers], defaultOutput: 91) == 79, "the Mac's own speakers win over an HDMI monitor listed first")
check(FindTone.pick([virtual, monitor], defaultOutput: 91) == 91, "without speakers the default output plays")
check(FindTone.pick([virtual, monitor], defaultOutput: 5) == 91, "a virtual output is passed over")
check(FindTone.pick([], defaultOutput: 7) == 7, "with no outputs listed the default output is used")

check(RadioTiming.rescanSeconds <= 20, "the scan starts over at least as often as devices are read")
check(RadioTiming.rescanSeconds * 2 < RadioTiming.sightingSeconds, "a device heard by every other scan still stays listed")
check(RadioTiming.readAgainSeconds < RadioTiming.rescanSeconds, "a PC read a few seconds late is read again on the next scan")
check(RadioTiming.linuxRefreshSeconds > RadioTiming.rescanSeconds &&
      RadioTiming.linuxRefreshSeconds + RadioTiming.readLinkSeconds < RadioTiming.sightingSeconds,
      "a Linux Link write covers a scan and leaves time to resume reads")
check(RadioTiming.rescanSeconds + RadioTiming.readLinkSeconds < RadioTiming.sightingSeconds, "a PC stays on BLE across one slow read")
check(RadioTiming.readsAdvertised(due: true, reading: false), "a device advertised without addresses is read when due")
check(!RadioTiming.readsAdvertised(due: true, reading: true), "not while a read of it is under way")
check(!RadioTiming.readsAdvertised(due: false, reading: false), "not before its last read is old")
check(RadioTiming.rescans(watchingSignal: false), "without the signal followed the scan starts over")
check(!RadioTiming.rescans(watchingSignal: true), "while the signal is followed every advertisement already arrives")
check(RadioTiming.ringLinkSeconds <= 3, "a ring looks again within seconds, not on the next press")
check(RadioTiming.readLinkSeconds < RadioTiming.rescanSeconds, "a hung read is given up before the next scan")
check(RadioTiming.readGivesUp(stillReading: true, ringPending: false), "a read that hung lets the device be read again")
check(!RadioTiming.readGivesUp(stillReading: false, ringPending: false), "a finished read is left alone")
check(!RadioTiming.readGivesUp(stillReading: true, ringPending: true), "a ring keeps its own watch")
check(RadioTiming.ringLooksAgain(pending: true, connected: false), "a ring still waiting for its link looks for the device anew")
check(!RadioTiming.ringLooksAgain(pending: true, connected: true), "a linked ring is left to finish")
check(!RadioTiming.ringLooksAgain(pending: false, connected: false), "a delivered ring does not scan again")

var link = LinkFind()
let pc = UUID(), central = UUID(), other = UUID(), now = Date()
let packet = Data((0..<155).map(UInt8.init))
link.note(central: central, device: pc, now: now)
check(link.central(for: pc, now: now) == central, "route only to the PC that wrote its presence")
check(link.central(for: other) == nil, "another PC has no route")
check(link.central(for: pc, now: now.addingTimeInterval(45)) == nil, "stale presence expires")
check(!link.enqueue(packet, for: other, limit: 20), "unknown subscribers cannot receive a ring")
check(link.enqueue(packet, for: central, limit: 20), "minimum BLE payload")
var pieces: [Data] = []
link.drain(central) { piece in
    guard pieces.count < 2 else { return false }
    pieces.append(piece)
    return true
}
link.note(central: central, device: pc)
link.drain(central) { pieces.append($0); return true }
check(pieces.count == 10, "backpressure resumes from the first unsent notification")
for (index, piece) in pieces.enumerated() {
    check(piece.count <= 20 && piece.prefix(3) == Data([0x46, UInt8(index), 10]), "Windows link framing")
}
check(Data(pieces.flatMap { $0.dropFirst(3) }) == packet, "all signed bytes survive")
let stop = Data(repeating: 7, count: 155)
check(link.enqueue(packet, for: central, limit: 20) && link.enqueue(stop, for: central, limit: 182), "stop replaces a waiting ring")
pieces = []
link.drain(central) { pieces.append($0); return true }
check(pieces == [Data([0x46, 0, 1]) + stop], "stop fits in one notification")
link.note(central: other, device: pc)
check(!link.enqueue(packet, for: central, limit: 20), "reconnected PC releases old route")
link.forget(other)
check(link.central(for: pc) == nil, "unsubscribe removes route")

print("find device tests passed")

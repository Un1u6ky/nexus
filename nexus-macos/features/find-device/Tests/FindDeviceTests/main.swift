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

print("find device tests passed")

import Foundation
import NexusRemoteAudio

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

var overflow = RemotePCMQueue(rate: 48_000, maxMilliseconds: 200, startMilliseconds: 60)
overflow.push(Array(repeating: 1, count: 100))
overflow.push(Array(repeating: 2, count: 48_000 * 200 / 1000))
check(overflow.count == 48_000 * 200 / 1000, "the queue keeps only the newest 200 ms")
check(overflow.pull(count: 10) == Array(repeating: Int16(2), count: 10), "overflow drops the oldest samples")

var playback = RemotePCMQueue(rate: 48_000, maxMilliseconds: 200, startMilliseconds: 60)
check(playback.pull(count: 10) == nil, "playback waits until the start threshold")
playback.push(Array(repeating: 1, count: 48_000 * 60 / 1000 - 1))
check(playback.pull(count: 10) == nil, "one sample short of the threshold still waits")
playback.push([1])
let taken = playback.pull(count: 10)
check(taken?.count == 10, "playback starts once 60 ms is buffered")
let rest = playback.count
check(playback.pull(count: rest + 1) == nil, "an underrun stops playback")
check(playback.pull(count: 10) == nil, "playback waits for the start threshold again")

let script = MicrophoneDriverCleanup.removalScript
check(script.contains("NexusMicrophone.driver"), "removal deletes the microphone driver")
check(script.contains("if [ -d \"$app\" ]"), "removal leaves the driver while the app is still installed")

print("remote audio tests passed")

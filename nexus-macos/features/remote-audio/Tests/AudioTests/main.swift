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

check(MicrophoneDriver.status(bundled: nil, installed: "a") == .notBundled, "a build without the driver shows no install button")
check(MicrophoneDriver.status(bundled: "a", installed: nil) == .missing, "no installed driver asks to install")
check(MicrophoneDriver.status(bundled: "b", installed: "a") == .outdated, "another hash in the app asks to update")
check(MicrophoneDriver.status(bundled: "a", installed: "a") == .current, "the same hash needs nothing")
check(MicrophoneDriver.status(bundled: "a", installed: "b", compatible: ["b", "c"]) == .current,
      "an equivalent driver from an older release needs no update")
check(MicrophoneDriver.status(bundled: "a", installed: "d", compatible: ["b", "c"]) == .outdated,
      "a driver whose hash is not recognized still needs an update")
let install = MicrophoneDriver.installScript
let remove = install.range(of: "rm -rf ")
let copy = install.range(of: "cp -R ")
check(remove != nil && copy != nil && remove!.lowerBound < copy!.lowerBound, "install removes the old driver before copying the new one")
check(install.contains("quoted form of source") && install.contains("quoted form of target"), "install quotes both paths")
check(install.contains("with administrator privileges"), "install asks for an administrator once")
check(install.contains(":_coreaudiod") && install.contains("chmod 640") && !install.contains("chmod 666"), "only this user and coreaudiod can reach the microphone files")
check(MicrophoneDriver.installedPath == "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver", "the driver goes where coreaudiod and SystemMicrophone look")

print("remote audio tests passed")

import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusDeviceControl

check(VolumeStep.next(0.5, up: true) == 9.0 / 16, "one step up is a sixteenth")
check(VolumeStep.next(0, up: false) == 0, "the volume does not go below zero")
check(VolumeStep.next(1, up: true) == 1, "the volume does not go above one")
let state = MacControl.state()
check(state.actions.contains("lock") && state.actions.contains("play-pause"), "the Mac offers device and media actions")
check(state.volume.map { (0...1).contains($0) } ?? true, "the volume is between zero and one")
check(ControlState(volume: 3, muted: nil, actions: []).volume == 1, "a volume out of range is clamped")
check(MacControl.run(ControlCommand(feature: "device-control", action: "self-destruct")) != nil, "an unknown command is refused")
print("device control tests passed")

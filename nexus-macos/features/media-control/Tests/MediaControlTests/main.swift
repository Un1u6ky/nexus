import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusMediaControl

check(MediaKeys.code(for: "play-pause") == 16 && MediaKeys.code(for: "next") == 17 && MediaKeys.code(for: "previous") == 18, "the media keys match ev_keymap.h")
check(MediaKeys.code(for: "eject") == nil, "other keys are not pressed")
check(MediaKeys.data1(code: 16, down: true) == 0x100A00, "a key down event carries the key and the down flag")
check(MediaKeys.data1(code: 16, down: false) == 0x100B00, "a key up event carries the up flag")
check(ControlCommand.mediaActions.allSatisfy { MediaKeys.code(for: $0) != nil }, "every media action has a key")
print("media control tests passed")

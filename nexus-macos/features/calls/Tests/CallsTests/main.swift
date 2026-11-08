import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusCalls

check(CallDial.clean("tel:+31%2020%20555") == "+31 20 555", "a tel link keeps its number")
check(CallDial.clean("+1 (555) 010-0199") == "+1 (555) 010-0199", "a written number stays as written")
check(CallDial.clean("call me") == nil, "words are not a number")
check(CallDial.clean("tel:112?x=1") == "112", "the query of a link is dropped")
let dial = CallDial(number: "112", name: "Emergency")
check(FeatureWire.decode(CallDial.self, FeatureWire.encode(dial) ?? "") == dial, "the dial round-trips")
print("calls tests passed")

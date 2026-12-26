import Foundation
import HeadsetWire
@testable import NexusPhoneHeadset

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

let missing = URL(fileURLWithPath: "/nonexistent/NexusHeadset")

Task { @MainActor in
    let suite = "NexusHeadsetTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let disabled = PhoneHeadsetManager(helperURL: missing, defaults: defaults)
    check(!disabled.enabled, "the helper setting is off by default")

    let off = PhoneHeadsetManager(helperURL: missing, defaults: defaults)
    off.startIfEnabled()
    check(!off.running, "the helper is not launched while disabled")
    check(off.error == nil, "a disabled helper does not report an error")

    let on = PhoneHeadsetManager(helperURL: missing, defaults: defaults)
    on.enabled = true
    check(!on.running, "a missing helper is not launched")
    check(on.error != nil, "a missing helper is reported")

    on.enabled = false
    check(!on.running, "turning the setting off leaves no helper running")
    check(on.selectedPhone == nil, "no phone is selected before pairing")

    let state = HeadsetState(
        phones: [HeadsetPhone(id: "00:11:22:33:44:55", name: "Phone")],
        link: .connected,
        call: .incoming,
        caller: "+1 555 0100",
        audio: true,
        muted: false,
        canHold: true,
        audioFailed: false
    )
    check(try! JSONDecoder().decode(HeadsetState.self, from: JSONEncoder().encode(state)).call == .incoming,
          "headset state round-trips")
    defaults.removePersistentDomain(forName: suite)
    print("headset tests passed")
    exit(0)
}
RunLoop.main.run()

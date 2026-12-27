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

    let visible = NSRect(x: 10, y: 20, width: 1440, height: 900)
    let origin = PhoneHeadsetManager.callPanelOrigin(for: NSSize(width: 420, height: 260), in: visible)
    check(origin.x == 1030 && origin.y == 340, "the headset call panel sits centred on the right edge")

    let named = PhoneHeadsetManager.callerDisplay(caller: "+31 6 1234 5678", contactName: "Anna de Vries")
    check(named.title == "Anna de Vries" && named.subtitle == "+31 6 1234 5678", "a named caller shows the name and number")
    let unknown = PhoneHeadsetManager.callerDisplay(caller: "+31 6 1234 5678", contactName: nil)
    check(unknown.title == "+31 6 1234 5678" && unknown.subtitle == nil, "an unknown caller shows the number")
    let same = PhoneHeadsetManager.callerDisplay(caller: "Anna de Vries", contactName: "Anna de Vries")
    check(same.title == "Anna de Vries" && same.subtitle == nil, "a caller already named by the phone is not repeated")
    check(PhoneHeadsetManager.callerText(caller: "+31 6 1234 5678", contactName: "Anna de Vries") == "Anna de Vries · +31 6 1234 5678",
          "the compact caller row shows name and number")
    let phoneName = PhoneHeadsetManager.callerDisplay(caller: "Old Name", callerNumber: "+7 996 031-05-01", contactName: "New Name")
    check(phoneName.title == "New Name" && phoneName.subtitle == "+7 996 031-05-01",
          "the phone's current name wins and the number stays under it")
    defaults.removePersistentDomain(forName: suite)
    print("headset tests passed")
    exit(0)
}
RunLoop.main.run()

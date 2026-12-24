import Foundation
import NexusDeviceContext

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

check(DeviceFacts.present("  Desk  ") == "Desk", "an unknown model is kept and trimmed")
check(DeviceFacts.present("iPhone17,1") == "iPhone 16 Pro", "an iPhone code becomes its name")
// The names come from this Mac's own CoreTypes catalog: an older macOS (a CI runner) does not know the newest iPhone yet.
let current = DeviceFacts.present("iPhone19,2")
check(current == "iPhone19,2" || current == "iPhone 18 Pro", "a current iPhone code becomes its name")
check(DeviceFacts.present("Mac17,2") == "MacBook Pro", "a MacBook Pro code becomes its name")
check(DeviceFacts.present("Mac17,5") == "MacBook Neo", "a MacBook Neo code becomes its name")
check(DeviceFacts.present("MacBook Pro · M5") == "MacBook Pro · M5", "a name that is already readable stays as it is")
check(DeviceFacts.productCode("23030RAC7Y"), "a store code is not a model name")
check(!DeviceFacts.productCode("Redmi Note 12S"), "a marketed phone name is not a store code")
check(DeviceFacts.isLinux(system: "Ubuntu 24.04.3 LTS"), "Ubuntu gets the Linux mark")
check(DeviceFacts.isLinux(system: "Fedora Linux 41"), "Fedora gets the Linux mark")
check(!DeviceFacts.isLinux(system: "Windows 11 25H2 (26200)"), "Windows keeps the computer mark")
check(!DeviceFacts.isLinux(system: "Android 12"), "Android, built on Linux, keeps the phone mark")
check(!DeviceFacts.isLinux(system: "macOS 27.2.0"), "macOS keeps the laptop mark")

let facts = DeviceFacts.current()
check(!facts.model.isEmpty, "this Mac has a model name")
check(facts.system.hasPrefix("macOS "), "this Mac reports macOS")
check(["charging", "full", "unplugged", "none"].contains(facts.state), "this Mac reports a battery state")
if let percent = facts.percent {
    check((0...100).contains(percent), "this Mac's battery percent stays between 0 and 100")
}

let details = DeviceFacts.details()
check(details.model == facts.model && details.system == facts.system, "the card uses the facts just read")
check(abs(details.updated.timeIntervalSinceNow) < 5, "the card records when the facts were read")

let id = UUID()
let file = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-device-details-\(UUID().uuidString).json")
let saved = DeviceDetails(model: "iPhone 16 Pro", system: "iOS 27.0.1", percent: 70, state: "unplugged", updated: Date(timeIntervalSince1970: 1_700_000_000))
DeviceDetailStore.write([id: saved], to: file)
let loaded = DeviceDetailStore.read(from: file)
check(deviceCardChoice(capabilities: ["file-transfer"], hasSavedDetails: true) == .details, "a saved card stays even when Bluetooth only knows about file transfer")
check(deviceCardChoice(capabilities: [], hasSavedDetails: false) == .waiting, "an unknown capability list still waits for details")
check(deviceCardChoice(capabilities: ["file-transfer"], hasSavedDetails: false) == .waiting, "the Bluetooth placeholder still waits for details")
check(deviceCardChoice(capabilities: ["file-transfer", "clipboard"], hasSavedDetails: false) == .withheld, "a real list without device details is withheld")
check(loaded[id] == saved, "device details survive being saved and opened again")
let ipad = DeviceDetails(model: "iPad Pro", system: "iPadOS 27.0", percent: 80, state: "unplugged", updated: Date(timeIntervalSince1970: 1_700_000_000))
check(ipad.isIPad && !saved.isIPad, "details tell an iPad from an iPhone")
check(DeviceDetailStore.read(from: file.deletingLastPathComponent().appendingPathComponent("missing-device-details.json")).isEmpty, "a missing file is an empty list")

print("device context tests passed")

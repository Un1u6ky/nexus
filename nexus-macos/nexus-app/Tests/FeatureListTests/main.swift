import Foundation
import NexusCore
import NexusFeatureMenu

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

check(PlannedFeature.all.isEmpty, "every feature of the catalog has its own page, so nothing waits under Coming later")
check(
    PlannedFeature.all.allSatisfy { $0.menuTitle == "\($0.title) (not working)" },
    "every unfinished feature is marked not working in the list"
)
check(Set(PlannedFeature.all.map(\.id)).count == PlannedFeature.all.count, "each feature appears once")
let wire = FeatureWire.encode(HandoffOpen(url: "https://example.com/a"))
check(wire == #"{"feature":"handoff","kind":"open","url":"https://example.com/a"}"#, "a feature message has the shape the core checks: \(wire ?? "nil")")

let phone = UUID()
var permissions = DevicePermissions()
check(permissions.allows(.clipboard, phone) && permissions.allows(.remote, phone), "a new device may do everything")
permissions.set(.remote, phone, allowed: false)
check(!permissions.allows(.remote, phone) && permissions.allows(.clipboard, phone), "turning off the remote leaves the clipboard on")
check(DevicePermissions(stored: permissions.stored) == permissions, "the permissions read back as they were saved")
permissions.forget(phone)
check(permissions.allows(.remote, phone), "a removed device starts again with everything on")
check(DevicePermissions(stored: ["unknown": [phone.uuidString]]).allows(.remote, phone), "an unknown kind in the file is ignored")

let computer = UUID()
var computerPermissions = DevicePermissions()
computerPermissions.set(.pointer, computer, allowed: false)
computerPermissions.set(.links, computer, allowed: false)
check(!computerPermissions.allows(.pointer, computer) && !computerPermissions.allows(.links, computer) && computerPermissions.allows(.clipboard, computer), "a computer's pointer and links turn off on their own")
check(DevicePermissions(stored: computerPermissions.stored) == computerPermissions, "pointer and links read back as they were saved")

print("feature list tests passed")

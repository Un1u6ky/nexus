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

print("feature list tests passed")

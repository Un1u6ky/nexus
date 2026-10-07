import Foundation
import NexusCore
import NexusFeatureMenu

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

check(!PlannedFeature.all.isEmpty, "the Mac lists the features that are not built yet")
check(
    PlannedFeature.all.allSatisfy { $0.menuTitle == "\($0.title) (not working)" },
    "every unfinished feature is marked not working in the list"
)
check(Set(PlannedFeature.all.map(\.id)).count == PlannedFeature.all.count, "each feature appears once")

print("feature list tests passed")

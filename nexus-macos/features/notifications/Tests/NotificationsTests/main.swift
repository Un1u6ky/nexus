import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusNotifications

let post = NotificationPost(id: "n1", app: "Nexus", title: String(repeating: "t", count: 400), body: "b", time: 5)
check(post.title.count == 256, "a long title is cut to what the core accepts")
let json = FeatureWire.encode(post) ?? ""
check(FeatureWire.envelope(json) == FeatureEnvelope(feature: "notifications", kind: "post", requestId: nil), "the envelope names the feature")
check(FeatureWire.decode(NotificationPost.self, json) == post, "the message round-trips")
print("notifications tests passed")

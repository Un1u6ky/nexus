import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusActivityHandoff

check(HandoffRule.message(for: "example.com/page")?.url == "https://example.com/page", "a bare host becomes an https link")
check(HandoffRule.message(for: "hello there")?.text == "hello there", "plain words go as text")
check(HandoffRule.message(for: "   ") == nil, "an empty field sends nothing")
check(HandoffOpen.link(from: "file:///etc/hosts") == nil, "a file link is never sent")
check(HandoffOpen.link(from: "tel:+31205550100") != nil, "a tel link is a link")
let link = HandoffOpen(url: "https://example.com")
check(HandoffRule.action(for: link, openLinks: true) == .open(URL(string: "https://example.com")!), "a link opens when allowed")
check(HandoffRule.action(for: link, openLinks: false) == .copy("https://example.com"), "a link goes to the clipboard when opening is off")
check(HandoffRule.action(for: HandoffOpen(text: "note"), openLinks: true) == .copy("note"), "text goes to the clipboard")
check(HandoffRule.action(for: HandoffOpen(url: "javascript:alert(1)"), openLinks: true) == .ignore, "an unknown scheme is not opened")
let json = FeatureWire.encode(link) ?? ""
check(FeatureWire.decode(HandoffOpen.self, json) == link, "the message round-trips")
var history: [HandoffItem] = []
for index in 0..<7 {
    history = HandoffHistory.adding(HandoffItem(peerName: "iPhone", incoming: index % 2 == 0, url: "https://example.com/\(index)", text: nil), to: history)
}
check(history.count == 5, "the history keeps five")
check(history.first?.url == "https://example.com/6" && history.last?.url == "https://example.com/2", "newest first, oldest dropped")
check(HandoffHistory.decode(HandoffHistory.encode(history)) == history, "the history comes back after Nexus closes")
check(HandoffHistory.decode(Data("not a list".utf8)).isEmpty && HandoffHistory.decode(nil).isEmpty, "a broken or missing file is an empty history")
print("handoff tests passed")

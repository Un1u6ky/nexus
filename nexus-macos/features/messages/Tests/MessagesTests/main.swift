import Foundation
import NexusCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

import NexusMessages

check(MessageDraft.recipients("+31 20 555, anna@example.com; nonsense") == ["+31 20 555", "anna@example.com"], "numbers and addresses are kept, words dropped")
let sms = MessageDraft.parse(sms: URL(string: "sms:+3120555?body=On%20my%20way")!)
check(sms?.recipients == ["+3120555"] && sms?.body == "On my way", "an sms link fills the message")
check(MessageDraft.parse(sms: URL(string: "https://example.com")!) == nil, "only sms links are messages")
let compose = MessageCompose(recipients: Array(repeating: "1", count: 30), body: "x")
check(compose.recipients.count == 20, "at most twenty recipients")
print("messages tests passed")

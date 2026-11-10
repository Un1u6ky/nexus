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

check(OneTimeCode.find(in: "Your verification code is 482913. Do not share it.") == "482913", "the code after the word is found")
check(OneTimeCode.find(in: "123456 is your Nexus code") == "123456", "the code before the word is found")
check(OneTimeCode.find(in: "Код подтверждения: 4821. Никому его не сообщайте.") == "4821", "a Russian message gives its code")
check(OneTimeCode.find(in: "Покупка 2500 руб. Код: 907 114") == "907114", "a price is skipped and a spaced code is joined")
check(OneTimeCode.find(in: "Пароль 55120 для входа, звонок с +79161234567") == "55120", "a phone number is not a code")
check(OneTimeCode.find(in: "Оплата 1500 ₽ прошла 10.11.2026 в 12:45") == nil, "a message without the word has no code")
check(OneTimeCode.find(in: "Your code expires on 2026-11-10") == nil, "a date is not a code")
check(OneTimeCode.find(in: "Meet at 1830 near the cafe") == nil, "a plain number is not a code")
print("notifications tests passed")

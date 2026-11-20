import AppKit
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
check(!json.contains("reply"), "a notification that takes no reply does not say so")
let answerable = FeatureWire.decode(NotificationPost.self, #"{"feature":"notifications","kind":"post","id":"n2","app":"Chat","title":"Anna","body":"Hi","time":1,"reply":true}"#)
check(answerable?.reply == true, "a phone says when a notification takes a reply")
let answer = FeatureWire.encode(NotificationReply(id: "n2", text: String(repeating: "я", count: 3000))) ?? ""
check(FeatureWire.envelope(answer)?.kind == "reply", "a reply names its kind")
check((FeatureWire.decode(NotificationReply.self, answer)?.text.utf8.count ?? 0) <= 4096, "a long reply is cut to what the core accepts")

check(OneTimeCode.find(in: "Your verification code is 482913. Do not share it.") == "482913", "the code after the word is found")
check(OneTimeCode.find(in: "123456 is your Nexus code") == "123456", "the code before the word is found")
check(OneTimeCode.find(in: "Код подтверждения: 4821. Никому его не сообщайте.") == "4821", "a Russian message gives its code")
check(OneTimeCode.find(in: "Покупка 2500 руб. Код: 907 114") == "907114", "a price is skipped and a spaced code is joined")
check(OneTimeCode.find(in: "Пароль 55120 для входа, звонок с +79161234567") == "55120", "a phone number is not a code")
check(OneTimeCode.find(in: "Оплата 1500 ₽ прошла 10.11.2026 в 12:45") == nil, "a message without the word has no code")
check(OneTimeCode.find(in: "Your code expires on 2026-11-10") == nil, "a date is not a code")
check(OneTimeCode.find(in: "Meet at 1830 near the cafe") == nil, "a plain number is not a code")
// A code copied on arrival stays private and gives the pasteboard back; one copied by hand stays.
let testBoard = NSPasteboard(name: NSPasteboard.Name("nexus.tests.\(UUID().uuidString)"))
testBoard.clearContents()
testBoard.setString("copied before", forType: .string)
let codes = CodePasteboard(board: testBoard, keep: 0.2)
codes.copy("482913", putBackLater: true)
check(testBoard.string(forType: .string) == "482913", "the code is on the pasteboard")
check(CodePasteboard.isPrivate(testBoard.types), "the code is marked private")
try? await Task.sleep(nanoseconds: 700_000_000)
check(testBoard.string(forType: .string) == "copied before", "what was copied before comes back")
codes.copy("111222", putBackLater: true)
testBoard.clearContents()
testBoard.setString("copied after", forType: .string)
try? await Task.sleep(nanoseconds: 700_000_000)
check(testBoard.string(forType: .string) == "copied after", "a copy made in the meantime is left alone")
codes.copy("333444", putBackLater: false)
try? await Task.sleep(nanoseconds: 700_000_000)
check(testBoard.string(forType: .string) == "333444", "a code copied by hand stays")
testBoard.releaseGlobally()
// A chat posts each new message under one id: each stays in the list, and only the newest can be answered.
let history = NotificationsModel()
history.copyCodes = false
let phone = UUID()
func posted(_ body: String) -> String {
    FeatureWire.encode(NotificationPost(id: "chat-1", app: "Telegram", title: "Anna", body: body, time: 10, reply: true)) ?? ""
}
history.receive(posted("Hi"), from: "Pixel", id: phone)
history.receive(posted("How are you?"), from: "Pixel", id: phone)
check(history.received.map(\.body) == ["How are you?", "Hi"], "each message of a chat is its own entry, newest first")
check(history.received[0].canReply && !history.received[1].canReply, "only the newest message of a chat can be answered")
history.receive(posted("How are you?"), from: "Pixel", id: phone)
check(history.received.count == 2, "the same message posted again only updates its entry")
history.receive(FeatureWire.encode(NotificationDismiss(id: "chat-1")) ?? "", from: "Pixel", id: phone)
check(history.received.count == 2 && !history.received[0].canReply, "a message read on the phone stays in the list until Clear")
history.clear()
check(history.received.isEmpty, "Clear empties the list")
print("notifications tests passed")

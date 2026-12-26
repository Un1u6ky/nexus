import Foundation
import NexusCore
import NexusMessages

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

func object(_ json: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

check(MessageDraft.recipients("+31 20 555, anna@example.com; nonsense") == ["+31 20 555", "anna@example.com"], "numbers and addresses are kept, words dropped")
let sms = MessageDraft.parse(sms: URL(string: "sms:+3120555?body=On%20my%20way")!)
check(sms?.recipients == ["+3120555"] && sms?.body == "On my way", "an sms link fills the message")
check(MessageDraft.parse(sms: URL(string: "https://example.com")!) == nil, "only sms links are messages")
let compose = MessageCompose(recipients: Array(repeating: "1", count: 30), body: "x")
check(compose.recipients.count == 20, "at most twenty recipients")

check(MessagesModel.canSend(address: "+31 20 555", body: "Hello"), "a written number takes SMS")
check(MessagesModel.canSend(address: "+3120", body: String(repeating: "я", count: 2048)), "a body of 4096 UTF-8 bytes fits")
check(!MessagesModel.canSend(address: "+3120", body: String(repeating: "я", count: 2049)), "a body over 4096 UTF-8 bytes is refused")
check(!MessagesModel.canSend(address: "+3120", body: "  \n "), "blank SMS body is refused")
check(!MessagesModel.canSend(address: "anna@example.com", body: "Hello"), "email is not an SMS recipient")
check(!MessagesModel.canSend(address: "+3120, +3121", body: "Hello"), "one SMS has one recipient")
check(!MessagesModel.canSend(address: "+3120;", body: "Hello"), "semicolon is not a send recipient")
check(MessagesModel.canSend(address: "+3120", body: "Hi"), "a plain number sends SMS")

Task { @MainActor in
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-messages-tests-\(UUID().uuidString)")

    // Legacy iPhone/old Android: opens the phone's own composer, saves the draft and expects no result.
    var legacySent: [String] = []
    let legacyId = UUID()
    let legacyChannel = PhoneChannel(directory: root, id: legacyId, feature: FeatureName.messages, extended: false)
    legacyChannel.send = { json in legacySent.append(json); return true }
    let legacy = MessagesModel(channel: legacyChannel, phone: "iPhone")
    legacy.to = "+3120"
    legacy.body = "On my way"
    check(legacy.writeOnPhone(), "legacy compose is sent")
    let legacyCompose = object(legacySent.last ?? "")
    check(legacyCompose["kind"] as? String == "compose" && legacyCompose["requestId"] == nil, "legacy compose has no requestId")
    check(legacyCompose["recipients"] as? [String] == ["+3120"] && legacyCompose["body"] as? String == "On my way", "legacy compose carries recipients and text")
    check(legacy.status == String(localized: "iPhone opens the message. Tap Send on the phone."), "legacy compose points at the phone")
    check(legacy.body.isEmpty && legacy.to == "+3120", "legacy compose clears only the text")
    check(legacy.drafts.first?.body == "On my way", "the draft is kept locally")
    let legacyReloaded = MessagesModel(channel: PhoneChannel(directory: root, id: legacyId, feature: FeatureName.messages, extended: false), phone: "iPhone")
    check(legacyReloaded.drafts.first?.body == "On my way", "the draft survives a restart")
    legacy.fill(MessageCompose(recipients: ["anna@example.com", "+3120"], body: "Hi"))
    check(legacy.to == "anna@example.com, +3120" && legacy.body == "Hi", "a compose draft fills the form")

    // Extended Android: threads, pages, conversations, direct SMS and delivery reports.
    var sent: [String] = []
    let extId = UUID()
    let extChannel = PhoneChannel(directory: root, id: extId, feature: FeatureName.messages, extended: true)
    extChannel.send = { json in sent.append(json); return true }
    let model = MessagesModel(channel: extChannel, phone: "Pixel")
    var incomingCalls: [(String, String)] = []
    model.onIncoming = { thread, message in incomingCalls.append((thread.threadId, message.messageId)) }
    model.start()
    let threadsRequest = object(sent.last ?? "")
    check(threadsRequest["kind"] as? String == "threads-request" && threadsRequest["limit"] as? Int == 50 && threadsRequest["cursor"] == nil, "start asks for the first threads page")
    let threadsId = threadsRequest["requestId"] as? String ?? ""
    check(!model.available, "threads are unavailable before the reply")
    model.to = "+3120"
    model.body = "Hi"
    check(!model.sendNew(), "direct SMS waits for the phone to answer")
    check(sent.count == 1, "nothing else is sent before the phone answers")

    model.receive(#"{"feature":"messages","kind":"threads","requestId":"\#(threadsId)","cursor":"nextThreads","items":[{"threadId":"t1","address":"+3120","name":"Anna","body":"Older","time":1000,"unread":1},{"threadId":"t2","address":"+3121","body":"Newer","time":2000,"unread":2}]}"#)
    check(model.available && model.threads.map(\.threadId) == ["t2", "t1"], "threads are ordered newest first")
    check(model.threads.first?.unread == 2 && model.threads.last?.name == "Anna", "unread counts and names are kept")
    check(model.threadsCursor == "nextThreads" && model.unreadTotal == 3, "the threads cursor is kept")
    let reloadedThreads = MessagesModel(channel: PhoneChannel(directory: root, id: extId, feature: FeatureName.messages, extended: true), phone: "Pixel")
    check(reloadedThreads.threads.map(\.threadId) == ["t2", "t1"], "threads survive a restart")

    model.loadMoreThreads()
    let moreThreads = object(sent.last ?? "")
    check(moreThreads["kind"] as? String == "threads-request" && moreThreads["cursor"] as? String == "nextThreads", "Load more threads sends the cursor")
    let moreThreadsId = moreThreads["requestId"] as? String ?? ""
    model.receive(#"{"feature":"messages","kind":"threads","requestId":"\#(moreThreadsId)","items":[{"threadId":"t2","address":"+3121","body":"Newer","time":2000,"unread":2},{"threadId":"t0","address":"+3100","body":"Oldest","time":500,"unread":0}]}"#)
    check(model.threads.map(\.threadId) == ["t2", "t1", "t0"] && model.threadsCursor == nil, "older threads merge without duplicates")

    let t2 = model.threads.first { $0.threadId == "t2" }!
    model.select(t2)
    let threadRequest = object(sent.last ?? "")
    check(threadRequest["kind"] as? String == "thread-request" && threadRequest["threadId"] as? String == "t2" && threadRequest["before"] == nil && threadRequest["limit"] as? Int == 50, "opening a thread asks for its newest messages")
    check(model.loadingThread && model.selected?.threadId == "t2" && model.to == "+3121", "the opened thread is selected")
    let threadId = threadRequest["requestId"] as? String ?? ""
    model.receive(#"{"feature":"messages","kind":"thread","requestId":"\#(threadId)","threadId":"t2","cursor":"olderMessage","items":[{"messageId":"m2","address":"+3121","body":"Second","time":2000,"direction":"outgoing","state":"sent"},{"messageId":"m1","address":"+3121","body":"First","time":1500,"direction":"incoming"}]}"#)
    check(model.conversation.map(\.messageId) == ["m1", "m2"], "a conversation is in time order")
    check(model.conversation.first?.direction == .incoming && model.conversation.last?.state == "sent", "directions and phone states are kept")
    check(model.before == "olderMessage" && !model.loadingThread, "the thread cursor is kept")
    model.loadMoreThread()
    let olderRequest = object(sent.last ?? "")
    check(olderRequest["kind"] as? String == "thread-request" && olderRequest["before"] as? String == "olderMessage" && olderRequest["threadId"] as? String == "t2", "Load older messages sends before")
    let olderId = olderRequest["requestId"] as? String ?? ""
    model.receive(#"{"feature":"messages","kind":"thread","requestId":"\#(olderId)","threadId":"t2","items":[{"messageId":"m0","address":"+3121","body":"Zeroth","time":1000,"direction":"incoming"}]}"#)
    check(model.conversation.map(\.messageId) == ["m0", "m1", "m2"] && model.before == nil, "older messages merge in time order")

    model.body = "Hello"
    check(model.sendInThread(), "an SMS is sent from an open thread")
    let sendRequest = object(sent.last ?? "")
    check(sendRequest["kind"] as? String == "send" && sendRequest["threadId"] as? String == "t2" && sendRequest["recipients"] as? [String] == ["+3121"] && sendRequest["body"] as? String == "Hello", "SMS send carries one number and its text")
    let sendId = sendRequest["requestId"] as? String ?? ""
    check(model.body.isEmpty, "sending clears the input")
    check(model.conversation.contains { $0.messageId == sendId && $0.state == "sending" && $0.direction == .outgoing }, "the outgoing SMS appears at once as sending")

    model.receive(#"{"feature":"messages","kind":"result","requestId":"\#(sendId)","ok":true}"#)
    check(model.outbox.first { $0.message.messageId == sendId }?.message.state == "sent", "an accepted send is Sent, not Delivered")
    model.receive(#"{"feature":"messages","kind":"status","requestId":"\#(sendId)","messageId":"\#(sendId)","state":"delivered"}"#)
    check(model.outbox.first { $0.message.messageId == sendId }?.message.state == "delivered", "only a delivery report makes it Delivered")
    model.receive(#"{"feature":"messages","kind":"status","requestId":"\#(sendId)","messageId":"\#(sendId)","state":"failed"}"#)
    check(model.outbox.first { $0.message.messageId == sendId }?.message.state == "delivered", "a late failure does not overwrite Delivered")
    let reloadedOutbox = MessagesModel(channel: PhoneChannel(directory: root, id: extId, feature: FeatureName.messages, extended: true), phone: "Pixel")
    check(reloadedOutbox.outbox.first { $0.message.messageId == sendId }?.message.state == "delivered", "sent and delivered states survive a restart")

    model.body = "Second"
    check(model.sendInThread(), "a second SMS is sent")
    let secondId = object(sent.last ?? "")["requestId"] as? String ?? ""
    model.receive(#"{"feature":"messages","kind":"status","requestId":"\#(secondId)","messageId":"\#(secondId)","state":"sent"}"#)
    check(model.outbox.first { $0.message.messageId == secondId }?.message.state == "sent", "a sent report sets Sent")
    model.receive(#"{"feature":"messages","kind":"status","requestId":"\#(secondId)","messageId":"\#(secondId)","state":"failed"}"#)
    check(model.outbox.first { $0.message.messageId == secondId }?.message.state == "failed", "a failed report sets Not delivered")
    check(model.status == String(localized: "The phone could not complete the request."), "a failed report shows a reason")

    model.body = "Third"
    check(model.sendInThread(), "a third SMS is sent")
    let thirdId = object(sent.last ?? "")["requestId"] as? String ?? ""
    extChannel.expire(now: Date().addingTimeInterval(PhoneChannel.requestTimeout + 1))
    check(model.outbox.first { $0.message.messageId == thirdId }?.message.state == "unknown", "a silent send is No confirmation, not a false success")
    check(model.status == String(localized: "The phone did not respond."), "a silent send reports no answer")

    model.body = "Fourth"
    check(model.sendInThread(), "a fourth SMS is sent")
    let fourthId = object(sent.last ?? "")["requestId"] as? String ?? ""
    model.receive(#"{"feature":"messages","kind":"error","requestId":"\#(fourthId)","reason":"permission"}"#)
    check(model.outbox.first { $0.message.messageId == fourthId }?.message.state == "failed", "a refused send is Not delivered")
    check(model.status == String(localized: "Grant the required permission to Nexus on your phone."), "a refused send shows why")

    model.receive(#"{"feature":"messages","kind":"incoming","threadId":"t3","message":{"messageId":"in1","address":"+3130","body":"Hi there","time":3000,"direction":"incoming"}}"#)
    check(incomingCalls.count == 1 && incomingCalls[0] == ("t3", "in1"), "an incoming SMS reports once")
    check(model.threads.first?.threadId == "t3" && model.threads.first?.body == "Hi there" && model.threads.first?.unread == 1, "an incoming SMS updates its thread and unread count")
    model.receive(#"{"feature":"messages","kind":"incoming","threadId":"t3","message":{"messageId":"in1","address":"+3130","body":"Hi there","time":3000,"direction":"incoming"}}"#)
    check(incomingCalls.count == 1 && model.threads.first?.unread == 1, "a repeated incoming SMS is ignored")
    model.receive(#"{"feature":"messages","kind":"incoming","threadId":"t1","message":{"messageId":"in2","address":"+3120","body":"Again","time":3100,"direction":"incoming"}}"#)
    check(model.threads.first?.threadId == "t1" && model.threads.first?.unread == 2, "an existing thread moves up with its new unread message")
    let t3 = model.threads.first { $0.threadId == "t3" }!
    model.select(t3)
    check(model.conversation.contains { $0.messageId == "in1" }, "an incoming SMS is in its conversation")

    // Extended compose opens the phone's Messages app and waits for the result.
    model.to = "anna@example.com, +3120"
    model.body = "Ready"
    check(model.writeOnPhone(), "extended compose is sent")
    let composeRequest = object(sent.last ?? "")
    check(composeRequest["kind"] as? String == "compose" && composeRequest["requestId"] is String, "extended compose has a requestId")
    let composeId = composeRequest["requestId"] as? String ?? ""
    check(model.status == String(localized: "Waiting for the phone…"), "extended compose waits for the phone")
    model.receive(#"{"feature":"messages","kind":"result","requestId":"\#(composeId)","ok":true}"#)
    check(model.status == String(localized: "Opened on the phone."), "an accepted compose says the phone opened it")
    model.to = "+3120"
    model.body = "Again"
    check(model.writeOnPhone(), "compose is sent again")
    let composeId2 = object(sent.last ?? "")["requestId"] as? String ?? ""
    model.receive(#"{"feature":"messages","kind":"result","requestId":"\#(composeId2)","ok":false,"error":"unavailable"}"#)
    check(model.status == String(localized: "This action is unavailable on the phone."), "a refused compose shows why")

    // Clear removes the local copy, not the phone's messages.
    model.clear()
    check(model.threads.isEmpty && model.outbox.isEmpty && model.drafts.isEmpty && model.selected == nil && !model.available, "Clear removes the local SMS copy")
    let cleared = MessagesModel(channel: PhoneChannel(directory: root, id: extId, feature: FeatureName.messages, extended: true), phone: "Pixel")
    check(cleared.threads.isEmpty && cleared.outbox.isEmpty && cleared.drafts.isEmpty, "a cleared SMS copy stays cleared after restart")

    // A thread change reloads threads and the open thread.
    var changeSent: [String] = []
    let changeChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.messages, extended: true)
    changeChannel.send = { json in changeSent.append(json); return true }
    let changed = MessagesModel(channel: changeChannel, phone: "Pixel")
    changed.start()
    let changeThreadsId = object(changeSent.last ?? "")["requestId"] as? String ?? ""
    changed.receive(#"{"feature":"messages","kind":"threads","requestId":"\#(changeThreadsId)","items":[{"threadId":"t1","address":"+3120","name":"Anna","body":"Hi","time":1000,"unread":0}]}"#)
    changed.select(changed.threads[0])
    let changeThreadId = object(changeSent.last ?? "")["requestId"] as? String ?? ""
    changed.receive(#"{"feature":"messages","kind":"thread","requestId":"\#(changeThreadId)","threadId":"t1","items":[{"messageId":"m1","address":"+3120","body":"Hi","time":1000,"direction":"incoming"}]}"#)
    changed.receive(#"{"feature":"messages","kind":"changed","scope":"threads"}"#)
    let changeKinds = changeSent.compactMap { object($0)["kind"] as? String }
    check(changeKinds.filter { $0 == "threads-request" }.count >= 2 && changeKinds.filter { $0 == "thread-request" }.count >= 2, "a threads change reloads the list and the open thread")

    // Invalid replies, timeout and disabled errors are reported honestly.
    var badSent: [String] = []
    let badChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.messages, extended: true)
    badChannel.send = { json in badSent.append(json); return true }
    let bad = MessagesModel(channel: badChannel, phone: "Pixel")
    bad.start()
    let badThreadsId = object(badSent.last ?? "")["requestId"] as? String ?? ""
    bad.receive(#"{"feature":"messages","kind":"threads","requestId":"\#(badThreadsId)","items":[{"threadId":"","address":"+3120","body":"Hi","time":1000,"unread":0}]}"#)
    check(!bad.available && bad.syncStatus == String(localized: "The phone sent an invalid reply."), "an invalid threads page is refused")
    bad.loadThreads()
    let disabledId = object(badSent.last ?? "")["requestId"] as? String ?? ""
    bad.receive(#"{"feature":"messages","kind":"error","requestId":"\#(disabledId)","reason":"disabled"}"#)
    check(!bad.available && bad.syncStatus == String(localized: "Turn on sharing for this feature on your phone."), "a disabled phone explains why")
    bad.receive(#"{"feature":"messages","kind":"incoming","threadId":"t9","message":{"messageId":"mx","address":"+3120","body":"Hi","time":1000,"direction":"outgoing"}}"#)
    check(bad.threads.isEmpty, "an outgoing incoming-reply is ignored")
    bad.receive(#"{"feature":"messages","kind":"error","reason":"disabled"}"#)
    check(bad.status == String(localized: "Turn on sharing for this feature on your phone."), "an error without a requestId explains the failure")
    bad.loadThreads()
    let timeoutModelChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.messages, extended: true)
    timeoutModelChannel.send = { _ in true }
    let timeoutModel = MessagesModel(channel: timeoutModelChannel, phone: "Pixel")
    timeoutModel.start()
    timeoutModelChannel.expire(now: Date().addingTimeInterval(PhoneChannel.requestTimeout + 1))
    check(timeoutModel.syncStatus == String(localized: "The phone did not respond.") && !timeoutModel.loadingThreads, "a silent threads request times out")

    // A new SMS to a number without a thread shows its status under the new-message form.
    var looseSent: [String] = []
    let looseChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.messages, extended: true)
    looseChannel.send = { json in looseSent.append(json); return true }
    let loose = MessagesModel(channel: looseChannel, phone: "Pixel")
    loose.start()
    let looseThreadsId = object(looseSent.last ?? "")["requestId"] as? String ?? ""
    loose.receive(#"{"feature":"messages","kind":"threads","requestId":"\#(looseThreadsId)","items":[]}"#)
    loose.to = "+31999"
    loose.body = "Hello"
    check(loose.sendNew(), "a new SMS to an unknown number is sent")
    let looseRequest = object(looseSent.last ?? "")
    check(looseRequest["kind"] as? String == "send" && looseRequest["threadId"] == nil && looseRequest["recipients"] as? [String] == ["+31999"], "a new SMS has no threadId yet")
    check(loose.looseOutbox.count == 1 && loose.looseOutbox.first?.message.state == "sending", "its status is visible under the new-message form")
    let looseId = looseRequest["requestId"] as? String ?? ""
    loose.receive(#"{"feature":"messages","kind":"status","requestId":"\#(looseId)","messageId":"\#(looseId)","state":"delivered"}"#)
    check(loose.looseOutbox.first?.message.state == "delivered", "its delivery status updates")
    loose.clear()

    let removedId = UUID()
    let removedChannel = PhoneChannel(directory: root, id: removedId, feature: FeatureName.messages, extended: true)
    removedChannel.save(MessageCacheProbe())
    PhoneChannel.remove(root, removedId)
    check(removedChannel.load(MessageCacheProbe.self) == nil, "Remove deletes the messages copy")

    try? FileManager.default.removeItem(at: root)
    print("messages tests passed")
    exit(0)
}
RunLoop.main.run()

private struct MessageCacheProbe: Codable, Equatable {}

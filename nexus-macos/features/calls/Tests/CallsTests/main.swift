import AppKit
import Foundation
import NexusCore
import NexusCalls

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

func object(_ json: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

func decodeFailure(_ json: String) -> String {
    FeatureWire.decode(PhoneReply.self, json)?.failure ?? ""
}

private struct ChannelCache: Codable, Equatable {
    var value: Int
}

check(CallDial.clean("tel:+31%2020%20555") == "+31 20 555", "a tel link keeps its number")
check(CallDial.clean("+1 (555) 010-0199") == "+1 (555) 010-0199", "a written number stays as written")
check(CallDial.clean("call me") == nil, "words are not a number")
check(CallDial.clean("tel:112?x=1") == "112", "the query of a link is dropped")
let dial = CallDial(number: "112", name: "Emergency")
check(FeatureWire.decode(CallDial.self, FeatureWire.encode(dial) ?? "") == dial, "the dial round-trips")

let ringing = LiveCall(callId: "c1", state: .ringing, direction: .incoming, number: "+3120", name: "Anna",
                       app: "Phone", since: 1000, actions: ["answer", "decline"])
check(ringing.can("answer") && ringing.can("decline"), "a ringing call can be answered and declined")
check(!ringing.can("end") && !ringing.can("hold") && !ringing.can("keypad"), "a ringing call has no in-call actions")
let active = LiveCall(callId: "c1", state: .active, direction: .incoming, number: "", name: nil, app: nil,
                      since: 1000, actions: ["end", "mute", "hold", "keypad"])
check(active.can("end") && active.can("mute") && active.can("hold") && active.can("keypad"), "an active call takes its listed actions")
check(!active.can("answer") && !active.can("resume") && !active.can("drop"), "unlisted or wrong-state actions are refused")
let held = LiveCall(callId: "c1", state: .held, direction: .incoming, number: "", name: nil, app: nil,
                    since: 1000, actions: ["end", "resume", "keypad"])
check(held.can("resume") && held.can("keypad") && !held.can("hold"), "a held call can resume")
let dialing = LiveCall(callId: "c2", state: .dialing, direction: .outgoing, number: "112", name: nil, app: nil,
                       since: 1000, actions: ["end"])
check(dialing.can("end"), "a dialing call can end")

Task { @MainActor in
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-calls-tests-\(UUID().uuidString)")
    let phoneId = UUID()

    // PhoneChannel: persistence, removal, request matching and timeout.
    let channel = PhoneChannel(directory: root, id: phoneId, feature: FeatureName.calls, extended: true)
    check(channel.load(ChannelCache.self) == nil, "no cache before the first save")
    channel.save(ChannelCache(value: 5))
    check(channel.load(ChannelCache.self) == ChannelCache(value: 5), "the local copy round-trips")
    let messageChannel = PhoneChannel(directory: root, id: phoneId, feature: FeatureName.messages, extended: true)
    messageChannel.save(ChannelCache(value: 7))
    PhoneChannel.remove(root, phoneId)
    check(channel.load(ChannelCache.self) == nil && messageChannel.load(ChannelCache.self) == nil, "Remove deletes both feature copies")

    var sent: [String] = []
    var banners: [String?] = []
    var timeouts: [(String, String)] = []
    channel.send = { json in sent.append(json); return true }
    channel.banner = { banners.append($0) }
    channel.timeout = { id, kind in timeouts.append((id, kind)) }
    var tracked = CallDial(number: "112", name: "Emergency")
    tracked.requestId = "req1"
    check(channel.request(tracked, id: "req1", kind: "dial"), "a request with a working send is pending")
    check(sent.count == 1 && object(sent[0])["requestId"] as? String == "req1", "the request carries its requestId")
    check(channel.kind("req1") == "dial", "the pending request remembers its kind")
    channel.expire(now: Date().addingTimeInterval(PhoneChannel.requestTimeout + 1))
    check(timeouts.count == 1 && timeouts[0].0 == "req1" && timeouts[0].1 == "dial", "a silent phone times out once")
    check(channel.kind("req1") == nil, "a timed-out request is gone")
    channel.expire(now: Date().addingTimeInterval(100))
    check(timeouts.count == 1, "a timed-out request does not fire again")
    channel.banner?("Incoming call")
    channel.stop()
    check(channel.send == nil && channel.banner == nil && channel.timeout == nil, "stop clears the live session")
    check(banners.count == 2 && banners[0] == "Incoming call" && banners[1] == nil, "stopping takes the banner away")

    var failingTimeouts = 0
    let failing = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.calls, extended: true)
    failing.send = { _ in false }
    failing.timeout = { _, _ in failingTimeouts += 1 }
    check(!failing.request(tracked, id: "req2", kind: "dial"), "a failed send is reported")
    failing.expire(now: Date().addingTimeInterval(PhoneChannel.requestTimeout + 1))
    check(failingTimeouts == 0, "a request that was not sent has no timeout")

    check(decodeFailure(#"{"reason":"disabled"}"#) == String(localized: "Turn on sharing for this feature on your phone."), "disabled is explained")
    check(decodeFailure(#"{"reason":"permission"}"#) == String(localized: "Grant the required permission to Nexus on your phone."), "permission is explained")
    check(PhoneRules.identifier("abc") && !PhoneRules.identifier("") && !PhoneRules.identifier(String(repeating: "a", count: 129)), "ids fit 1...128 bytes")
    check(PhoneRules.phoneNumber("+31 20 555") && !PhoneRules.phoneNumber("call me") && !PhoneRules.phoneNumber(""), "phone numbers are checked")

    // CallsModel: dial, reply, timeout and saved recent history.
    var modelSent: [String] = []
    let modelId = UUID()
    let modelChannel = PhoneChannel(directory: root, id: modelId, feature: FeatureName.calls, extended: true)
    modelChannel.send = { json in modelSent.append(json); return true }
    let model = CallsModel(channel: modelChannel, phone: "Pixel")
    check(model.dial("+31 20 555", name: "Anna"), "a valid number is dialled")
    check(model.recent.first?.number == "+31 20 555" && model.recent.first?.direction == .outgoing, "the dialled number is remembered")
    check(model.status == String(localized: "Waiting for the phone…"), "dialing waits for the phone")
    let dialRequest = object(modelSent.last ?? "")
    check(dialRequest["kind"] as? String == "dial" && dialRequest["requestId"] is String, "a new phone gets a tracked dial")
    let dialId = dialRequest["requestId"] as? String ?? ""
    model.receive(#"{"feature":"calls","kind":"result","requestId":"\#(dialId)","ok":true}"#)
    check(model.status == String(localized: "Opened on the phone."), "an accepted dial says the phone opened it")
    check(model.dial("not a number") == false, "a non-number is refused")

    // Legacy phones get the old dial without a requestId and no false confirmation.
    var legacySent: [String] = []
    let legacyChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.calls, extended: false)
    legacyChannel.send = { json in legacySent.append(json); return true }
    let legacy = CallsModel(channel: legacyChannel, phone: "iPhone")
    check(legacy.dial("+1 555 0100"), "a legacy phone still receives dial")
    let legacyRequest = object(legacySent.last ?? "")
    check(legacyRequest["kind"] as? String == "dial" && legacyRequest["requestId"] == nil, "legacy dial has no requestId")
    check(legacy.status == String(localized: "iPhone shows the call. Tap Call on the phone."), "legacy dial points at the phone")
    check(legacy.recent.count == 1, "legacy dial is in the local history")

    // Persistence across a new channel/model.
    let persisted = CallsModel(channel: PhoneChannel(directory: root, id: modelId, feature: FeatureName.calls, extended: true), phone: "Pixel")
    check(persisted.recent.first?.number == "+31 20 555", "dial history survives a restart")

    // History pages, cursor, dedup, timeout and clear.
    var historySent: [String] = []
    let historyId = UUID()
    let historyChannel = PhoneChannel(directory: root, id: historyId, feature: FeatureName.calls, extended: true)
    historyChannel.send = { json in historySent.append(json); return true }
    let history = CallsModel(channel: historyChannel, phone: "Pixel")
    history.load()
    let historyRequest = object(historySent.last ?? "")
    check(historyRequest["kind"] as? String == "history-request" && historyRequest["limit"] as? Int == 100 && historyRequest["cursor"] == nil, "history asks for the newest page")
    let historyRequestId = historyRequest["requestId"] as? String ?? ""
    history.receive(#"{"feature":"calls","kind":"history","requestId":"\#(historyRequestId)","cursor":"older","items":[{"id":"c2","number":"+3121","direction":"outgoing","missed":false,"time":2000,"duration":15},{"id":"c1","number":"+3120","name":"Anna","direction":"incoming","missed":true,"time":1000,"duration":0}]}"#)
    check(history.history.map(\.id) == ["c2", "c1"] && history.cursor == "older", "a history page is saved with its cursor")
    check(history.history.first?.missed == false && history.history.last?.missed == true, "missed calls are kept")
    history.loadMore()
    let moreRequest = object(historySent.last ?? "")
    check(moreRequest["cursor"] as? String == "older", "Load more sends the cursor back")
    let moreId = moreRequest["requestId"] as? String ?? ""
    history.receive(#"{"feature":"calls","kind":"history","requestId":"\#(moreId)","items":[{"id":"c2","number":"+3121","direction":"outgoing","missed":false,"time":2000,"duration":15},{"id":"c0","number":"+3110","direction":"incoming","missed":false,"time":500,"duration":31}]}"#)
    check(history.history.map(\.id) == ["c2", "c1", "c0"] && history.cursor == nil, "older pages merge without duplicates")
    history.load()
    check(history.loadingHistory, "a refresh shows it is loading")
    historyChannel.expire(now: Date().addingTimeInterval(PhoneChannel.requestTimeout + 1))
    check(history.historyStatus == String(localized: "The phone did not respond.") && !history.loadingHistory, "a silent history request is reported")
    history.receive(#"{"feature":"calls","kind":"history","requestId":"invalid","cursor":"x","items":[]}"#)
    check(history.history.count == 3, "an unknown history reply is ignored")
    history.clear()
    check(history.history.isEmpty && history.recent.isEmpty, "Clear removes the local history copy")
    historyChannel.stop()
    let cleared = CallsModel(channel: PhoneChannel(directory: root, id: historyId, feature: FeatureName.calls, extended: true), phone: "Pixel")
    check(cleared.history.isEmpty && cleared.recent.isEmpty, "a cleared history stays cleared after restart")

    // Live state, controls, mute, keypad and status errors.
    var liveSent: [String] = []
    let liveChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.calls, extended: true)
    liveChannel.send = { json in liveSent.append(json); return true }
    let live = CallsModel(channel: liveChannel, phone: "Pixel")
    live.receive(#"{"feature":"calls","kind":"ringing","callId":"call1","state":"ringing","direction":"incoming","number":"+3120","name":"Anna","app":"WhatsApp","since":1000,"actions":["answer","decline"]}"#)
    check(live.live?.state == .ringing && live.live?.actions == ["answer", "decline"], "a ringing state arrives")
    check(live.command("answer", callId: "call1"), "answer is accepted while ringing")
    let answerRequest = object(liveSent.last ?? "")
    check(answerRequest["kind"] as? String == "command" && answerRequest["action"] as? String == "answer" && answerRequest["callId"] as? String == "call1", "a command carries its call and action")
    check(answerRequest["value"] == nil, "answer has no value")
    let answerId = answerRequest["requestId"] as? String ?? ""
    live.receive(#"{"feature":"calls","kind":"result","requestId":"\#(answerId)","ok":true}"#)
    check(live.status == String(localized: "Command accepted."), "an accepted command is confirmed")
    check(!live.command("keypad", value: "*", callId: "call1"), "keypad is refused before the call is active")

    live.receive(#"{"feature":"calls","kind":"state","callId":"call1","state":"active","direction":"incoming","number":"+3120","name":"Anna","app":"WhatsApp","since":1000,"actions":["end","mute","hold","keypad"]}"#)
    check(live.live?.state == .active && live.live?.can("hold") == true, "the same call becomes active")
    check(!live.command("keypad", value: "**", callId: "call1"), "two keypad digits are refused")
    check(live.command("keypad", value: "*", callId: "call1"), "one keypad digit is sent")
    let keypadRequest = object(liveSent.last ?? "")
    check(keypadRequest["action"] as? String == "keypad" && keypadRequest["value"] as? String == "*", "the keypad value travels")
    let keypadId = keypadRequest["requestId"] as? String ?? ""
    live.receive(#"{"feature":"calls","kind":"result","requestId":"\#(keypadId)","ok":true}"#)
    check(live.toggleMute(callId: "call1"), "mute is sent while active")
    let muteRequest = object(liveSent.last ?? "")
    check(muteRequest["action"] as? String == "mute" && muteRequest["value"] as? String == "true", "mute asks to mute first")
    let muteId = muteRequest["requestId"] as? String ?? ""
    live.receive(#"{"feature":"calls","kind":"result","requestId":"\#(muteId)","ok":true}"#)
    check(live.muted, "mute changes only after the phone accepts it")
    check(live.toggleMute(callId: "call1"), "unmute is sent next")
    let unmuteRequest = object(liveSent.last ?? "")
    check(unmuteRequest["value"] as? String == "false", "unmute asks to unmute")
    let unmuteId = unmuteRequest["requestId"] as? String ?? ""
    live.receive(#"{"feature":"calls","kind":"result","requestId":"\#(unmuteId)","ok":false,"error":"permission"}"#)
    check(live.muted && live.status == String(localized: "Grant the required permission to Nexus on your phone."), "a refused unmute leaves mute on and shows why")
    check(live.toggleMute(callId: "call1"), "unmute is tried again")
    let retryRequest = object(liveSent.last ?? "")
    check(retryRequest["value"] as? String == "false", "the retry still asks to unmute")
    let retryId = retryRequest["requestId"] as? String ?? ""
    live.receive(#"{"feature":"calls","kind":"result","requestId":"\#(retryId)","ok":true}"#)
    check(!live.muted, "an accepted unmute turns mute off")
    check(live.command("hold", callId: "call1"), "hold is sent while active")
    liveChannel.expire(now: Date().addingTimeInterval(PhoneChannel.requestTimeout + 1))
    check(live.status == String(localized: "The phone did not respond."), "a silent command reports no answer")
    live.receive(#"{"feature":"calls","kind":"state","callId":"other","state":"ended","direction":"incoming","number":"","since":1,"actions":[]}"#)
    check(live.live?.callId == "call1", "an end for another call does not hide this one")
    live.receive(#"{"feature":"calls","kind":"ended","callId":"call1","state":"ended","direction":"incoming","number":"+3120","name":"Anna","app":"WhatsApp","since":1000,"actions":[]}"#)
    check(live.live == nil, "the active call ends")
    live.receive(#"{"feature":"calls","kind":"changed","scope":"calls"}"#)
    check(object(liveSent.last ?? "")["kind"] as? String == "state-request", "a call change asks for current state")
    live.receive(#"{"feature":"calls","kind":"error","reason":"disabled"}"#)
    check(live.status == String(localized: "Turn on sharing for this feature on your phone."), "an error without a requestId explains a refused state request")

    // Legacy notification calls, missed history and dismiss.
    let defaults = UserDefaults.standard
    let oldWindowSetting = defaults.object(forKey: CallsModel.showCallWindowKey)
    defaults.set(false, forKey: CallsModel.showCallWindowKey)
    let notifChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.calls, extended: false)
    notifChannel.send = { _ in true }
    let notifications = CallsModel(channel: notifChannel, phone: "iPhone")
    notifications.notification(#"{"feature":"notifications","kind":"post","id":"n1","app":"Phone","title":"Anna","body":"Incoming call","time":10}"#)
    check(notifications.live?.state == .ringing && notifications.live?.name == "Anna" && notifications.live?.actions.isEmpty == true, "a call notification makes a card without invented controls")
    check(!notifications.callWindowOpen, "showCallWindow off keeps the window closed")
    notifications.notification(#"{"feature":"notifications","kind":"dismiss","id":"n1"}"#)
    check(notifications.live == nil, "dismissing the call notification clears the card")
    notifications.notification(#"{"feature":"notifications","kind":"post","id":"n2","app":"Phone","title":"+3120","body":"Missed call","time":12}"#)
    check(notifications.recent.first?.missed == true && notifications.recent.first?.number == "+3120", "a missed call notification enters local history")

    // The separate window follows showCallWindow and closes when the call ends.
    _ = NSApplication.shared
    defaults.removeObject(forKey: CallsModel.showCallWindowKey)
    let windowChannel = PhoneChannel(directory: root, id: UUID(), feature: FeatureName.calls, extended: true)
    windowChannel.send = { _ in true }
    let windowModel = CallsModel(channel: windowChannel, phone: "Pixel")
    windowModel.receive(#"{"feature":"calls","kind":"ringing","callId":"w1","state":"ringing","direction":"incoming","number":"112","since":1000,"actions":["answer","decline"]}"#)
    check(windowModel.callWindowOpen, "a ringing call opens the separate window by default")
    windowModel.receive(#"{"feature":"calls","kind":"state","callId":"w1","state":"active","direction":"incoming","number":"112","since":1000,"actions":["end"]}"#)
    check(windowModel.callWindowOpen, "accepting in the same call keeps the window")
    windowModel.receive(#"{"feature":"calls","kind":"ended","callId":"w1","state":"ended","direction":"incoming","number":"112","since":1000,"actions":[]}"#)
    check(!windowModel.callWindowOpen, "ending the call takes the window away")
    defaults.set(false, forKey: CallsModel.showCallWindowKey)
    windowModel.receive(#"{"feature":"calls","kind":"ringing","callId":"w2","state":"ringing","direction":"incoming","number":"112","since":1000,"actions":["answer","decline"]}"#)
    check(!windowModel.callWindowOpen, "showCallWindow off leaves the next call window closed")
    if let oldWindowSetting {
        defaults.set(oldWindowSetting, forKey: CallsModel.showCallWindowKey)
    } else {
        defaults.removeObject(forKey: CallsModel.showCallWindowKey)
    }
    try? FileManager.default.removeItem(at: root)
    print("calls tests passed")
    exit(0)
}
RunLoop.main.run()

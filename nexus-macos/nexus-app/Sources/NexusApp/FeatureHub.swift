import AppKit
import Combine
import NexusActivityHandoff
import NexusCalendar
import NexusCalls
import NexusContacts
import NexusCore
import NexusDeviceControl
import NexusMediaControl
import NexusMediaStreaming
import NexusMessages
import NexusNotifications
import NexusPhoneHeadset
import NexusPhotoLibrary
import NexusRemoteInput
import NexusPresence
import NexusQuietMode

/// Routes feature messages between the Rust core and the feature folders. The pages hold their own
/// models; this class only knows which device speaks which feature and how to reach it.
@MainActor
final class FeatureHub: ObservableObject {
    let quiet = QuietMode()
    let handoff = HandoffModel()
    let notifications = NotificationsModel()
    let headset = PhoneHeadsetManager.shared
    /// One call model and one message model per trusted phone that speaks the feature and is allowed here.
    private var callModels: [UUID: CallsModel] = [:]
    private var messageModels: [UUID: MessagesModel] = [:]
    @Published private(set) var phoneModelsRevision = 0
    private var dataDirectory: URL?
    private var suppressPhoneSync = false
    private var pendingCompose: MessageCompose?
    private var remoteSubscription: AnyCancellable?
    private var contactsSubscription: AnyCancellable?
    private var callSubscriptions: [UUID: AnyCancellable] = [:]
    let trackpad = PhoneTrackpad()
    let remote = RemoteControlModel()
    let photos = PhotoBrowserModel()
    let contacts = ContactsBrowserModel()
    let calendar = CalendarBrowserModel()
    let streaming = MediaStreamingModel()
    @Published var presence = PresenceBook()
    @Published var callPhone: UUID?
    /// What each confirmed device may do with this Mac, from its page under Devices.
    @Published var permissions = DevicePermissions(stored: UserDefaults.standard.dictionary(forKey: "Nexus.devicePermissions") as? [String: [String]] ?? [:]) {
        didSet {
            UserDefaults.standard.set(permissions.stored, forKey: "Nexus.devicePermissions")
            trackpad.releaseDisabled { !permissions.allows(.remote, $0) }
            onPermissions?()
            if !suppressPhoneSync { refreshPhones() }
        }
    }
    /// Runs after a device's permissions change, so the shared pointer can drop or take that computer.
    var onPermissions: (() -> Void)?
    /// Lock this Mac when the chosen phone goes away.
    @Published var lockWhenAway: Bool {
        didSet {
            UserDefaults.standard.set(lockWhenAway, forKey: "Nexus.lockWhenAway")
            away.reset()
            watchSignal?(lockWhenAway)
        }
    }
    @Published var awayPhone: UUID? {
        didSet {
            UserDefaults.standard.set(awayPhone?.uuidString, forKey: "Nexus.awayPhone")
            away.reset()
        }
    }
    @Published private(set) var awaySignal: Double?
    /// Seconds since the chosen phone was last heard, or nil before it was heard at all.
    @Published private(set) var awayQuiet: Int?
    private var away = AwayWatch()
    var watchSignal: ((Bool) -> Void)?
    private let presenceMonitor = PresenceMonitor()
    /// Files this Mac asked a phone for: they are taken without a prompt until the time runs out.
    private var expected: [UUID: (count: Int, until: Date)] = [:]

    /// Every name this Mac speaks. Old cores know the signed HELLO names; the newer ones travel in the
    /// advertisement only and are checked per message. `calls-remote` and `messages-sync` enable the extended phone schemas.
    static let capabilities = [
        FeatureName.handoff, FeatureName.notifications, FeatureName.calls, FeatureName.callsRemote,
        FeatureName.messages, FeatureName.messagesSync,
        FeatureName.deviceControl, FeatureName.mediaControl, FeatureName.presence, FeatureName.remoteInput,
        FeatureName.photos, FeatureName.contacts, FeatureName.calendar, FeatureName.mediaStreaming, FeatureName.quietMode,
    ]

    var deliver: ((String, UUID) -> Bool)?
    var localID: UUID?
    var webMediaOpen: ((UUID, Bool, Bool) -> Void)?
    var webMediaStop: ((UUID) -> Void)?
    var onRemoteState: ((String) -> Void)?
    var devices: () -> [NearbyDevice] = { [] }
    var openStream: ((NearbyDevice) -> Bool)?
    var streamSamples: ((UInt64, Data) -> Void)?
    var closeStream: (() -> Void)?

    init() {
        lockWhenAway = UserDefaults.standard.bool(forKey: "Nexus.lockWhenAway")
        awayPhone = UserDefaults.standard.string(forKey: "Nexus.awayPhone").flatMap(UUID.init(uuidString:))
        let send: (String, UUID) -> Void = { [weak self] json, id in _ = self?.deliver?(json, id) }
        remoteSubscription = remote.$allowed.sink { [weak self] allowed in
            if !allowed { self?.trackpad.releaseDisabled { _ in true } }
        }
        headset.contactName = { [weak self] number in self?.resolveCallerName(number) }
        contactsSubscription = contacts.$items.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.headset.refreshCaller() }
        }
        photos.send = send
        notifications.send = send
        contacts.send = send
        calendar.send = send
        photos.expectFiles = { [weak self] id, count in
            self?.expected[id] = (count, Date().addingTimeInterval(120))
        }
        streaming.open = { [weak self] id in
            guard let self, let device = self.devices().first(where: { $0.deviceId == id }) else { return false }
            return self.openStream?(device) ?? false
        }
        streaming.sendSamples = { [weak self] time, data in self?.streamSamples?(time, data) }
        streaming.close = { [weak self] in self?.closeStream?() }
    }

    func start(dataDirectory: URL) {
        headset.startIfEnabled()
        self.dataDirectory = dataDirectory
        quiet.send = { [weak self] json, id in _ = self?.deliver?(json, id) }
        quiet.peers = { [weak self] in self?.quietPeers() ?? [] }
        quiet.start()
        contacts.setCache(dataDirectory)
        headset.refreshCaller()
        presenceMonitor.onChange = { [weak self] state in self?.broadcast(state) }
        presenceMonitor.start()
        refreshPhones()
    }

    // MARK: Phone calls and messages

    func callsModel(for id: UUID) -> CallsModel? { callModels[id] }
    func messagesModel(for id: UUID) -> MessagesModel? { messageModels[id] }

    /// The caller name the phone itself shows: a live call's name first, then the latest named
    /// record in the phone's shared call history. Only when the phone has neither, use contacts
    /// cached for a currently trusted phone. Never fall back to stale contacts from another phone.
    private func resolveCallerName(_ caller: String) -> String? {
        let raw = caller.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        // The HFP caller ID already carries a name (no digits): show it exactly as sent.
        guard raw.contains(where: \.isNumber), !raw.contains(where: \.isLetter) else { return nil }
        for model in callModels.values {
            guard let live = model.live, ContactSearch.samePhone(live.number, raw),
                  let name = live.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            return name
        }
        var best: (time: Int64, name: String)?
        for model in callModels.values {
            for record in model.recent + model.history where ContactSearch.samePhone(record.number, raw) {
                guard let name = record.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty, name != record.number else { continue }
                if best == nil || record.time > best!.time { best = (record.time, name) }
            }
        }
        if let best { return best.name }
        if let phone = contacts.phone,
           devices().contains(where: { $0.deviceId == phone && $0.trust == .trusted }) {
            return contacts.name(forPhone: raw)
        }
        return nil
    }

    /// The trusted Android phone on screen for Calls & Messages; iPhone is handled by macOS itself.
    func phonePeer(_ id: UUID?) -> FeaturePeer? {
        let phones = devices().filter {
            $0.trust == .trusted && $0.online && $0.platform == .android
        }
        let device = id.flatMap { wanted in phones.first { $0.deviceId == wanted } } ?? (id == nil ? phones.first : nil)
        return device.map { FeaturePeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, online: $0.online) }
    }

    func supports(_ feature: String, phone id: UUID) -> Bool {
        devices().contains {
            $0.deviceId == id && $0.trust == .trusted && $0.online
                && $0.capabilities.contains(Capability(rawValue: feature))
        }
    }

    /// Keeps one live channel and one local copy per allowed phone and drops the ones that went away.
    func refreshPhones() {
        guard let directory = dataDirectory else { return }
        let phones = devices().filter {
            $0.trust == .trusted && $0.online && ($0.platform == .ios || $0.platform == .android)
        }
        var callWanted: [UUID: Bool] = [:]
        var messageWanted: [UUID: Bool] = [:]
        for device in phones {
            let caps = device.capabilities
            if permissions.allows(.calls, device.deviceId), caps.contains(Capability(rawValue: FeatureName.calls)) {
                callWanted[device.deviceId] = caps.contains(Capability(rawValue: FeatureName.callsRemote))
            }
            if permissions.allows(.messages, device.deviceId), caps.contains(Capability(rawValue: FeatureName.messages)) {
                messageWanted[device.deviceId] = caps.contains(Capability(rawValue: FeatureName.messagesSync))
            }
        }
        var changed = false
        for id in Array(callModels.keys) {
            guard let extended = callWanted[id], extended == callModels[id]?.channel.extended else {
                callModels.removeValue(forKey: id)?.stop()
                changed = true
                continue
            }
        }
        for (id, extended) in callWanted where callModels[id] == nil {
            guard let device = phones.first(where: { $0.deviceId == id }) else { continue }
            let channel = PhoneChannel(directory: directory, id: id, feature: FeatureName.calls, extended: extended)
            channel.send = { [weak self] json in self?.deliverToPhone(json, id: id, permission: .calls) ?? false }
            channel.banner = { [weak self] text in self?.showCallBanner(text) }
            let model = CallsModel(channel: channel, phone: device.deviceName)
            callModels[id] = model
            callSubscriptions[id] = model.objectWillChange.sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.headset.refreshCaller() }
            }
            model.start()
            changed = true
        }
        for id in Array(messageModels.keys) {
            guard let extended = messageWanted[id], extended == messageModels[id]?.channel.extended else {
                messageModels.removeValue(forKey: id)?.stop()
                changed = true
                continue
            }
        }
        for (id, extended) in messageWanted where messageModels[id] == nil {
            guard let device = phones.first(where: { $0.deviceId == id }) else { continue }
            let channel = PhoneChannel(directory: directory, id: id, feature: FeatureName.messages, extended: extended)
            channel.send = { [weak self] json in self?.deliverToPhone(json, id: id, permission: .messages) ?? false }
            let model = MessagesModel(channel: channel, phone: device.deviceName)
            model.onIncoming = { [weak self] thread, message in self?.incomingSMS(thread, message) }
            messageModels[id] = model
            if let draft = pendingCompose, callPhone == nil || callPhone == id {
                model.fill(draft)
                pendingCompose = nil
            }
            model.start()
            changed = true
        }
        if changed { phoneModelsRevision &+= 1 }
    }

    private func deliverToPhone(_ json: String, id: UUID, permission: DevicePermissions.Kind) -> Bool {
        guard permissions.allows(permission, id) else { return false }
        return deliver?(json, id) ?? false
    }

    private func dropPhoneModels(_ id: UUID) {
        var changed = false
        callSubscriptions.removeValue(forKey: id)
        if let model = callModels.removeValue(forKey: id) {
            model.stop()
            changed = true
        }
        if let model = messageModels.removeValue(forKey: id) {
            model.stop()
            changed = true
        }
        if changed { phoneModelsRevision &+= 1 }
    }

    /// Removes a phone's local copies and permissions after Remove or Block.
    func forget(_ id: UUID) {
        dropPhoneModels(id)
        if let directory = dataDirectory { PhoneChannel.remove(directory, id) }
        if callPhone == id { callPhone = nil }
        suppressPhoneSync = true
        var next = permissions
        next.forget(id)
        if next != permissions { permissions = next }
        suppressPhoneSync = false
    }

    /// Stops every phone channel and closes any call window, without deleting the local copies.
    func stop() {
        for id in Array(callModels.keys) { callModels.removeValue(forKey: id)?.stop() }
        for id in Array(messageModels.keys) { messageModels.removeValue(forKey: id)?.stop() }
        callSubscriptions.removeAll()
        phoneModelsRevision &+= 1
    }

    private func showCallBanner(_ text: String?) {
        if let text {
            notifications.showLocalBanner(title: text, body: "", id: "nexus.call.banner")
        } else {
            notifications.removeLocalBanner(id: "nexus.call.banner")
        }
    }

    private func incomingSMS(_ thread: SmsThread, _ message: SmsMessage) {
        let title = thread.name?.isEmpty == false ? thread.name! : thread.address
        notifications.showLocalBanner(title: title, body: message.body, id: "nexus.sms.\(message.messageId)")
    }

    // MARK: Lock when the phone goes away

    func heard(_ id: UUID, rssi: Int) {
        guard lockWhenAway, id == awayPhone else { return }
        away.heard(rssi: rssi, at: Date())
        awaySignal = away.signal
    }

    /// Called every second. Locks once when the phone went away and nobody uses the Mac.
    func checkAway() -> Bool {
        guard lockWhenAway, awayPhone != nil else { return false }
        let quiet = away.lastHeard.map { Int(Date().timeIntervalSince($0)) }
        if quiet != awayQuiet { awayQuiet = quiet }
        guard away.shouldLock(now: Date(), idle: PresenceMonitor.idleSeconds, locked: presenceMonitor.isLocked) else { return false }
        away.locked()
        awaySignal = away.signal
        return MacControl.lock() == nil
    }

    private func quietPeers() -> [UUID] {
        devices().filter { $0.trust == .trusted && $0.online && $0.capabilities.contains(Capability(rawValue: FeatureName.quietMode)) }.map(\.deviceId)
    }

    // MARK: Peers

    func peers(_ feature: String, phonesOnly: Bool = false) -> [FeaturePeer] {
        devices()
            .filter { $0.trust == .trusted && $0.online && $0.capabilities.contains(Capability(rawValue: feature)) }
            .filter { !phonesOnly || $0.platform == .ios || $0.platform == .android }
            .map { FeaturePeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, online: $0.online) }
    }

    private func name(of id: UUID) -> String {
        devices().first { $0.deviceId == id }?.deviceName ?? String(localized: "Device")
    }

    func send<T: Encodable>(_ message: T, to id: UUID) {
        guard let json = FeatureWire.encode(message) else { return }
        _ = deliver?(json, id)
    }

    /// Adds what this Mac tells one device beside its presence: where the shared pointer keeps that computer.
    var decoratePresence: ((inout PresenceState, UUID) -> Void)?
    /// A device said how it is doing; the app reads the shared pointer's place from it.
    var onPresence: ((UUID, PresenceState) -> Void)?

    /// Tells a device that just appeared how this Mac is doing.
    func greet(_ id: UUID) {
        if quietPeers().contains(id) {
            quiet.greet(id)
            quiet.request(id)
        }
        guard devices().contains(where: { $0.deviceId == id && $0.capabilities.contains(Capability(rawValue: FeatureName.presence)) }) else { return }
        sendPresence(presenceMonitor.current, to: id)
    }

    /// Sends this Mac's presence again to the computers in `ids` that speak it, such as after the pointer's place changed.
    func repeatPresence(to ids: [UUID]) {
        for peer in peers(FeatureName.presence) where ids.contains(peer.id) {
            sendPresence(presenceMonitor.current, to: peer.id)
        }
    }

    private func broadcast(_ state: PresenceState) {
        for peer in peers(FeatureName.presence) {
            sendPresence(state, to: peer.id)
        }
    }

    private func sendPresence(_ state: PresenceState, to id: UUID) {
        var state = state
        decoratePresence?(&state, id)
        presenceSentAt[id] = Date()
        send(state, to: id)
    }

    /// When this Mac last told each device how it is doing.
    private var presenceSentAt: [UUID: Date] = [:]

    /// A device that says how it is doing hears this Mac's state back, unless it heard it a moment ago. The
    /// greeting goes out while the connection is still being set up and could be lost, and the state is sent
    /// again only when it changes: a Linux PC showed no state for this Mac at all.
    private func answerPresence(from id: UUID) {
        guard PresenceRule.answers(lastSent: presenceSentAt[id], now: Date()) else { return }
        greet(id)
    }

    /// Whether an incoming transfer is one this Mac asked for. Each call counts one transfer.
    func takesTransfer(from id: UUID) -> Bool {
        guard var entry = expected[id], entry.until > Date(), entry.count > 0 else {
            expected[id] = nil
            return false
        }
        entry.count -= 1
        expected[id] = entry.count > 0 ? entry : nil
        return true
    }

    // MARK: Outgoing

    func dial(_ number: String, name: String?) {
        guard let clean = CallDial.clean(number) else { return }
        refreshPhones()
        let choices = peers(FeatureName.calls, phonesOnly: true).filter { permissions.allows(.calls, $0.id) }
        guard let phone = choices.first(where: { $0.id == callPhone }) ?? choices.first else { return }
        if let model = callModels[phone.id] {
            model.dial(clean, name: name)
        } else {
            send(CallDial(number: clean, name: name), to: phone.id)
        }
    }

    /// A message draft started from Contacts: pick the selected phone's model or keep it for when one connects.
    func startMessage(to address: String) {
        refreshPhones()
        let choices = peers(FeatureName.messages, phonesOnly: true).filter { permissions.allows(.messages, $0.id) }
        if let phone = choices.first(where: { $0.id == callPhone }) ?? choices.first,
           let model = messageModels[phone.id] {
            model.fill(MessageCompose(recipients: [address], body: ""))
        } else {
            pendingCompose = MessageCompose(recipients: [address], body: "")
        }
    }

    /// A tel: or sms: link opened on this Mac.
    func open(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "tel":
            guard let number = CallDial.clean(url.absoluteString) else { return false }
            dial(number, name: nil)
            return true
        case "sms":
            guard let compose = MessageDraft.parse(sms: url) else { return false }
            refreshPhones()
            let choices = peers(FeatureName.messages, phonesOnly: true).filter { permissions.allows(.messages, $0.id) }
            if let phone = choices.first(where: { $0.id == callPhone }) ?? choices.first,
               let model = messageModels[phone.id] {
                model.fill(compose)
            } else {
                pendingCompose = compose
            }
            return true
        default:
            return false
        }
    }

    // MARK: Incoming

    func receive(from id: UUID, feature: String, json: String) {
        let sender = name(of: id)
        let request = FeatureWire.envelope(json)
        if feature == FeatureName.calls || feature == FeatureName.messages || feature == FeatureName.notifications {
            refreshPhones()
        }
        switch feature {
        case FeatureName.quietMode:
            if quietPeers().contains(id) { quiet.receive(json, from: id) }
        case FeatureName.handoff:
            handoff.receive(json, from: sender, linksAllowed: permissions.allows(.links, id))
        case FeatureName.notifications:
            if permissions.allows(.calls, id), let model = callModels[id] {
                model.notification(json)
            }
            guard permissions.allows(.notifications, id) else { break }
            notifications.receive(json, from: sender, id: id)
        case FeatureName.calls:
            // A Mac places a call through its own iPhone with FaceTime, which asks first.
            if request?.kind == "dial" {
                guard permissions.allows(.calls, id),
                      let dial = FeatureWire.decode(CallDial.self, json),
                      let url = URL(string: "tel:" + dial.number.filter { !$0.isWhitespace }) else { break }
                NSWorkspace.shared.open(url)
                break
            }
            guard permissions.allows(.calls, id), let model = callModels[id] else { break }
            model.receive(json)
        case FeatureName.messages:
            if request?.kind == "compose" {
                guard let compose = FeatureWire.decode(MessageCompose.self, json) else { break }
                (callPhone.flatMap { messageModels[$0] } ?? messageModels.values.first)?.fill(compose)
                var link = "sms:" + compose.recipients.joined(separator: ",")
                if !compose.body.isEmpty, let body = compose.body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                    link += "&body=" + body
                }
                if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                break
            }
            guard permissions.allows(.messages, id), let model = messageModels[id] else { break }
            model.receive(json)
        case FeatureName.remoteInput:
            guard let input = FeatureWire.decode(InputMessage.self, json),
                  devices().contains(where: { $0.deviceId == id && ($0.platform == .ios || $0.platform == .android) && $0.trust == .trusted }) else { return }
            if input.kind == "release" { trackpad.release(id); return }
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            let unlocked = session?["CGSSessionScreenIsLocked"] as? Bool != true && session?[kCGSessionOnConsoleKey as String] as? Bool == true
            guard permissions.allows(.remote, id), remote.allowed, unlocked, !presenceMonitor.isLocked else {
                trackpad.release(id)
                send(InputState(enabled: false, actions: []), to: id)
                return
            }
            guard MacControl.hasAccessibility else {
                trackpad.release(id)
                MacControl.askAccessibility()
                send(FeatureError(feature: feature, requestId: nil, reason: String(localized: "Allow Nexus in Accessibility on your Mac to use the trackpad.")), to: id)
                return
            }
            if input.kind == "state-request" {
                send(InputState(enabled: true, actions: InputMessage.actions, spaces: true, magnify: true), to: id)
            } else {
                trackpad.receive(input, from: id)
            }
        case "camera":
            guard permissions.allows(.remote, id),
                  let data = json.data(using: .utf8),
                  let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let kind = value["kind"] as? String else { break }
            if kind == "web-open" {
                let camera = (value["camera"] as? Bool) ?? false
                let microphone = (value["microphone"] as? Bool) ?? false
                if camera || microphone { webMediaOpen?(id, camera, microphone) }
            } else if kind == "web-stop" {
                webMediaStop?(id)
            }
        case FeatureName.deviceControl, FeatureName.mediaControl:
            if request?.kind == "state", id != localID {
                onRemoteState?(json)
                break
            }
            control(json, kind: request?.kind, feature: feature, from: id, name: sender)
        case FeatureName.presence:
            presence.receive(json, from: id)
            if let state = FeatureWire.decode(PresenceState.self, json) {
                onPresence?(id, state)
                answerPresence(from: id)
            }
        case FeatureName.photos:
            if request?.kind == "list" || request?.kind == "thumbs" || request?.kind == "fetch" {
                send(FeatureError(feature: feature, requestId: request?.requestId, reason: String(localized: "This Mac does not share its photos.")), to: id)
            } else {
                photos.receive(json, from: id)
            }
        case FeatureName.contacts:
            if request?.kind == "list" {
                send(FeatureError(feature: feature, requestId: request?.requestId, reason: String(localized: "This Mac does not share its contacts.")), to: id)
            } else {
                contacts.receive(json, from: id)
            }
        case FeatureName.calendar:
            if request?.kind == "list" {
                send(FeatureError(feature: feature, requestId: request?.requestId, reason: String(localized: "This Mac does not share its calendar.")), to: id)
            } else {
                calendar.receive(json, from: id)
            }
        default:
            break
        }
    }

    private func control(_ json: String, kind: String?, feature: String, from id: UUID, name: String) {
        guard kind == "command" || kind == "state-request" else { return }
        guard permissions.allows(.remote, id) else {
            send(FeatureError(feature: feature, requestId: nil, reason: String(localized: "This Mac does not take remote commands from this phone. Turn it on in Nexus › Devices.")), to: id)
            return
        }
        guard remote.allowed else {
            send(FeatureError(feature: feature, requestId: nil, reason: String(localized: "This Mac does not take remote commands. Turn it on in Nexus › Remote control.")), to: id)
            return
        }
        if kind == "command", let command = FeatureWire.decode(ControlCommand.self, json) {
            let failure = feature == FeatureName.mediaControl ? MediaKeys.press(command.action) : MacControl.run(command)
            remote.note(command.action, from: name, failure: failure)
            if let failure {
                send(FeatureError(feature: feature, requestId: nil, reason: failure), to: id)
            }
        }
        // The volume changes a moment after the command, so the answer waits for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.send(MacControl.state(), to: id)
        }
    }
}

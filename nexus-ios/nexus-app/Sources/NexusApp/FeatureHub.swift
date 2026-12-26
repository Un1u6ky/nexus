import Combine
import SwiftUI
import UIKit

/// Feature messages on the iPhone: this phone is the remote and the source; computers are the targets.
/// It answers photo, contact, and calendar requests, shows what computers hand over in the Inbox, and
/// plays a computer's sound.
@MainActor
final class FeatureHub: ObservableObject {
    let quiet = QuietMode()
    let inbox = InboxStore()
    let tabletCalls = TabletCallsHistory()
    /// Replies go to the requesting iPad window. Each browser matches both the peer and request ID.
    let phoneReplies = PassthroughSubject<(peer: UUID, feature: String, json: String), Never>()
    let sound = MacSoundPlayer()
    let lockScreen = LockScreenRemote()
    private let photoSharing = PhotoSharing()
    private let contactSharing = ContactSharing()
    private let calendarSharing = CalendarSharing()
    enum DevicePermission: String, CaseIterable {
        case clipboard, links, notifications
    }

    @Published private var deniedPermissions = UserDefaults.standard.dictionary(forKey: "Nexus.devicePermissions") as? [String: [String]] ?? [:] {
        didSet { UserDefaults.standard.set(deniedPermissions, forKey: "Nexus.devicePermissions") }
    }

    func allows(_ kind: DevicePermission, from id: UUID) -> Bool {
        !(deniedPermissions[kind.rawValue]?.contains(id.uuidString) ?? false)
    }

    func setPermission(_ kind: DevicePermission, for id: UUID, allowed: Bool) {
        var denied = Set(deniedPermissions[kind.rawValue] ?? [])
        if allowed { denied.remove(id.uuidString) } else { denied.insert(id.uuidString) }
        deniedPermissions[kind.rawValue] = denied.isEmpty ? nil : denied.sorted()
    }

    func resetPermissions(for id: UUID) {
        for kind in DevicePermission.allCases where !allows(kind, from: id) {
            setPermission(kind, for: id, allowed: true)
        }
    }

    @Published var handoffHistory: [HandoffRecord] = []
    @Published var remoteSelection: UUID?
    @Published var remoteStates: [UUID: ControlState] = [:]
    @Published private var remoteErrors: [UUID: String] = [:]
    @Published var presence = PresenceBook()
    @Published var composing: MessageCompose?
    @Published var sharePhotos: Bool { didSet { UserDefaults.standard.set(sharePhotos, forKey: "Nexus.sharePhotos") } }
    @Published var shareContacts: Bool { didSet { UserDefaults.standard.set(shareContacts, forKey: "Nexus.shareContacts") } }
    @Published var shareCalendar: Bool { didSet { UserDefaults.standard.set(shareCalendar, forKey: "Nexus.shareCalendar") } }
    /// Mute this iPhone while its sound goes to a computer, and bring the volume back afterwards.
    @Published var muteWhileSending: Bool {
        didSet { UserDefaults.standard.set(muteWhileSending, forKey: "Nexus.muteWhileSending") }
    }
    /// Whether the broadcast extension is sending now, as it last wrote to the app group.
    @Published private(set) var sendingSound = false
    /// True while Nexus has this iPhone's volume to set. The hidden volume view is in the window only then.
    @Published private(set) var volumeViewNeeded = false
    private var volumeRetryPending = false
    private var volumeTries = 0
    private var requestedSoundDevice: UUID?
    /// The computer the iPhone's own sound goes to when the person broadcasts to Nexus.
    @Published var soundTarget: UUID? {
        didSet {
            requestedSoundDevice = nil
            UserDefaults.standard.set(soundTarget?.uuidString, forKey: "Nexus.soundTarget")
            updateSoundTarget()
        }
    }
    @Published private(set) var soundSource: UUID?
    private var forwards: [AnyCancellable] = []
    private var presenceNow = PresenceState(state: .active)

    static let capabilities = [
        FeatureName.handoff, FeatureName.notifications, FeatureName.calls, FeatureName.messages,
        FeatureName.deviceControl, FeatureName.mediaControl, FeatureName.presence, FeatureName.remoteInput,
        FeatureName.photos, FeatureName.contacts, FeatureName.calendar, FeatureName.mediaStreaming, FeatureName.quietMode,
    ]

    @Published var trackpadSpaces = false
    @Published var trackpadWindowSwitcher = false
    @Published var trackpadZoom = false
    @Published var trackpadReady = false
    @Published var trackpadError: String?
    var trackpadPeer: UUID?
    var writeInput: ((String, UUID) async -> Bool)?

    func openTrackpad(_ id: UUID) {
        trackpadReady = false
        trackpadError = nil
        trackpadSpaces = false
        trackpadWindowSwitcher = false
        trackpadZoom = false
        trackpadPeer = id
        send(InputMessage.stateRequest, to: id)
    }

    var deliver: ((String, UUID) -> Bool)?
    var sendFile: ((URL, UUID) -> Void)?
    var devices: () -> [NearbyDevice] = { [] }
    var isActive: () -> Bool = { true }
    var stopStream: (() -> Void)?

    init() {
        let defaults = UserDefaults.standard
        sharePhotos = defaults.bool(forKey: "Nexus.sharePhotos")
        shareContacts = defaults.bool(forKey: "Nexus.shareContacts")
        shareCalendar = defaults.bool(forKey: "Nexus.shareCalendar")
        soundTarget = defaults.string(forKey: "Nexus.soundTarget").flatMap(UUID.init(uuidString:))
        muteWhileSending = defaults.bool(forKey: "Nexus.muteWhileSending")
        handoffHistory = HandoffHistory.decode(defaults.data(forKey: HandoffHistory.key))
        PhoneSoundShare.watchSending { [weak self] in
            Task { @MainActor in
                self?.checkSending()
                // What the extension wrote can reach this process a moment after its note.
                try? await Task.sleep(nanoseconds: 300_000_000)
                self?.checkSending()
            }
        }
        let reply: (String, UUID) -> Void = { [weak self] json, id in _ = self?.deliver?(json, id) }
        photoSharing.reply = reply
        photoSharing.sendFile = { [weak self] url, id in self?.sendFile?(url, id) }
        contactSharing.reply = reply
        calendarSharing.reply = reply
        lockScreen.onAction = { [weak self] action in
            guard let self, let source = self.soundSource else { return }
            self.command(FeatureName.mediaControl, action, nil, to: source)
        }
        // The Devices badge, the history of a device, and the Media card read these stores through the app model.
        forwards.append(inbox.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        forwards.append(sound.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        LocalAlerts.shared.onOpen = { [weak self] id in
            guard let self, let item = self.inbox.item(id) else { return }
            self.act(item)
        }
        LocalAlerts.shared.onOpenLink = { UIApplication.shared.open($0) }
        HandoffIntentBridge.send = { [weak self] text in
            guard let self else { return String(localized: "Nexus is not running.") }
            guard let computer = self.handoffPeers().first else { return String(localized: "No trusted computer is nearby.") }
            guard let message = HandoffDraft.message(for: text) else { return String(localized: "There is nothing to open.") }
            guard self.sendHandoff(message, to: computer) else { return String(localized: "Could not send. Try again.") }
            return String(localized: "Sent to \(computer.name).")
        }
    }

    func start() {
        quiet.send = { [weak self] json, id in _ = self?.deliver?(json, id) }
        quiet.peers = { [weak self] in self?.quietPeers() ?? [] }
        quiet.notify = { state in
            LocalAlerts.shared.focusRequest(UIApplication.shared.applicationState == .active ? nil : state)
        }
        LocalAlerts.shared.onFocus = { [weak self] since, on in self?.quiet.openRequest(since: since, on: on) }
        quiet.start()
        LocalAlerts.shared.prepare()
    }

    private func quietPeers() -> [UUID] {
        devices().filter { $0.trust == .trusted && $0.online && $0.capabilities.contains(Capability(rawValue: FeatureName.quietMode)) }.map(\.deviceId)
    }

    // MARK: Peers

    func computers(_ feature: String) -> [FeaturePeer] {
        devices()
            .filter { $0.trust == .trusted && $0.online && $0.capabilities.contains(Capability(rawValue: feature)) }
            .filter {
                let mobile = $0.platform == .ios || $0.platform == .android
                let phoneClient = $0.capabilities.contains(Capability(rawValue: "phone-client"))
                return !mobile || (phoneClient && (feature == FeatureName.handoff || feature == FeatureName.mediaStreaming))
            }
            .map { FeaturePeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, online: $0.online) }
    }

    func mobilePeers(_ feature: String) -> [FeaturePeer] {
        devices().filter {
            $0.trust == .trusted && $0.online && ($0.platform == .ios || $0.platform == .android)
                && $0.capabilities.contains(Capability(rawValue: feature))
        }.map { FeaturePeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, online: $0.online) }
    }

    func handoffPeers() -> [FeaturePeer] {
        let computers = computers(FeatureName.handoff)
        guard UIDevice.current.userInterfaceIdiom == .pad else { return computers }
        let known = Set(computers.map(\.id))
        return computers + mobilePeers(FeatureName.handoff).filter { !known.contains($0.id) }
    }

    @discardableResult
    func sendPhoneRequest<T: Encodable>(_ message: T, feature: String, to id: UUID) -> Bool {
        guard let json = FeatureWire.encode(message), FeatureWire.envelope(json)?.feature == feature else { return false }
        return sendPhoneJSON(json, to: id)
    }

    func sendPhoneJSON(_ json: String, to id: UUID) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let envelope = FeatureWire.envelope(json),
              mobilePeers(envelope.feature).contains(where: { $0.id == id }),
              let deliver else { return false }
        _ = deliver(json, id)
        if envelope.feature == FeatureName.calls, let dial = FeatureWire.decode(CallDial.self, json) {
            tabletCalls.record(dial, on: name(of: id))
        }
        return true
    }

    func replyToNotification(_ item: InboxItem, text: String) -> Bool {
        guard let peer = item.peerId, let remote = item.remoteId, item.replyable, allows(.notifications, from: peer),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return sendPhoneRequest(NotificationReply(id: remote, text: text), feature: FeatureName.notifications, to: peer)
    }

    private func name(of id: UUID) -> String {
        devices().first { $0.deviceId == id }?.deviceName ?? String(localized: "Computer")
    }

    @discardableResult
    private func send<T: Encodable>(_ message: T, to id: UUID) -> Bool {
        guard let json = FeatureWire.encode(message) else { return false }
        return deliver?(json, id) ?? false
    }

    // MARK: Outgoing

    @discardableResult
    func sendHandoff(_ message: HandoffOpen, to peer: FeaturePeer) -> Bool {
        guard send(message, to: peer.id) else { return false }
        remember(HandoffRecord(peerName: peer.name, incoming: false, shown: message.url ?? message.text ?? ""))
        return true
    }

    func command(_ feature: String, _ action: String, _ value: Double?, to id: UUID? = nil) {
        guard let target = id ?? remoteSelection ?? computers(FeatureName.deviceControl).first?.id else { return }
        remoteErrors[target] = nil
        send(ControlCommand(feature: feature, action: action, value: value), to: target)
    }

    func remoteError(for id: UUID) -> String? { remoteErrors[id] }

    func refreshRemote(to recipient: UUID? = nil) {
        let peers = computers(FeatureName.deviceControl)
        guard let id = recipient ?? remoteSelection ?? peers.first?.id,
              let target = peers.first(where: { $0.id == id }) else { return }
        send(ControlStateRequest(), to: target.id)
    }

    func presenceChanged(_ state: PresenceKind) {
        guard state != presenceNow.state else { return }
        presenceNow = PresenceState(state: state)
        for computer in computers(FeatureName.presence) {
            send(presenceNow, to: computer.id)
        }
    }

    func greet(_ id: UUID) {
        if quietPeers().contains(id) {
            quiet.greet(id)
            quiet.request(id)
        }
        guard devices().contains(where: { $0.deviceId == id && $0.capabilities.contains(Capability(rawValue: FeatureName.presence)) }) else { return }
        send(presenceNow, to: id)
    }

    private func remember(_ record: HandoffRecord) {
        saveHandoffHistory(HandoffHistory.adding(record, to: handoffHistory))
    }

    func importSharedHandoffHistory(in container: URL) {
        let receipts = SharedLinks.sentRecords(in: container)
        guard !receipts.isEmpty else { return }
        let records = receipts.map(\.record)
        let ids = Set(records.map(\.id))
        let combined = records + handoffHistory.filter { !ids.contains($0.id) }
        saveHandoffHistory(Array(combined.sorted { $0.date > $1.date }.prefix(HandoffHistory.limit)))
        for receipt in receipts { try? FileManager.default.removeItem(at: receipt.file) }
    }

    func deleteHandoff(_ id: UUID) {
        saveHandoffHistory(handoffHistory.filter { $0.id != id })
    }

    func clearHandoffHistory() {
        saveHandoffHistory([])
    }

    private func saveHandoffHistory(_ next: [HandoffRecord]) {
        handoffHistory = next
        UserDefaults.standard.set(HandoffHistory.encode(handoffHistory), forKey: HandoffHistory.key)
    }

    // MARK: The iPhone's sound on a computer

    private func soundCandidates() -> [PhoneSoundShare.Target] {
        devices().compactMap { device in
            guard device.trust == .trusted, device.online,
                  UIDevice.current.userInterfaceIdiom == .pad || (device.platform != .ios && device.platform != .android)
                    || device.capabilities.contains(Capability(rawValue: "phone-client")),
                  device.capabilities.contains(Capability(rawValue: FeatureName.mediaStreaming)),
                  let host = device.lanService?.host, !host.isEmpty,
                  let port = device.lanService?.port, port != 0 else { return nil }
            return PhoneSoundShare.Target(id: device.deviceId, name: device.deviceName, host: host, port: port)
        }
    }

    func soundPeers(including selected: UUID?) -> [FeaturePeer] {
        let ids = Set(soundCandidates().map(\.id))
        let computers = computers(FeatureName.mediaStreaming)
        let known = Set(computers.map(\.id))
        let peers = computers + (UIDevice.current.userInterfaceIdiom == .pad
            ? mobilePeers(FeatureName.mediaStreaming).filter { !known.contains($0.id) } : [])
        let ready = peers.filter { ids.contains($0.id) }
        guard let selected, !ids.contains(selected),
              let device = devices().first(where: { $0.deviceId == selected && $0.trust == .trusted }) else { return ready }
        return [FeaturePeer(id: selected, name: device.deviceName, platform: device.platform, online: false)] + ready
    }

    func prepareSound(to id: UUID?) -> Bool {
        guard !sendingSound else { return id == nil || id == PhoneSoundShare.target?.id }
        requestedSoundDevice = id
        updateSoundTarget()
        return PhoneSoundShare.target != nil
    }

    /// Keep the card's target through the system broadcast picker, including if it goes offline there.
    func updateSoundTarget() {
        guard !sendingSound, !PhoneSoundShare.sendingNow() else { return }
        let candidates = soundCandidates()
        let target: PhoneSoundShare.Target?
        if let requestedSoundDevice {
            target = candidates.first { $0.id == requestedSoundDevice }
        } else {
            target = candidates.first { $0.id == soundTarget } ?? candidates.first
        }
        if PhoneSoundShare.target != target {
            PhoneSoundShare.target = target
        }
    }

    /// Follows the broadcast, mutes the phone when it starts, and brings the volume back once it stops.
    /// It runs the moment the broadcast extension says it started or stopped, and every second while Nexus
    /// is on screen. A broadcast started from Control Center while Nexus was closed is muted the next time
    /// Nexus is on screen.
    func checkSending() {
        // A broadcast whose extension iOS ended leaves its mark behind; the beat tells it from a live one.
        let sending = PhoneSoundShare.sendingNow()
        if sending != sendingSound {
            sendingSound = sending
            if !sending { updateSoundTarget() }
        }
        let step = SendingMute.step(sending: sending, enabled: muteWhileSending, remembered: PhoneSoundShare.volumeBeforeMute, current: PhoneVolume.current)
        let needed = SendingMute.needsVolumeView(step)
        // The view comes first; the volume is set on the next pass, a moment later, and the view goes after that.
        if needed != volumeViewNeeded { volumeViewNeeded = needed }
        switch step {
        case .mute(let level):
            if PhoneVolume.set(0) { PhoneSoundShare.volumeBeforeMute = level; volumeTries = 0 } else { checkSendingSoon() }
        case .restore(let level):
            if PhoneVolume.set(level) { PhoneSoundShare.volumeBeforeMute = nil; volumeTries = 0 } else { checkSendingSoon() }
        case .none:
            volumeTries = 0
        }
    }

    /// The hidden volume view was not in the window yet. Look again in a moment instead of a second later;
    /// after a few tries the every-second look takes over.
    private func checkSendingSoon() {
        guard !volumeRetryPending, volumeTries < SendingMute.quickTries else { return }
        volumeRetryPending = true
        volumeTries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + SendingMute.quickRetry) { [weak self] in
            self?.volumeRetryPending = false
            self?.checkSending()
        }
    }

    // MARK: Sound from a computer

    func soundOpened(from device: UUID?, sampleRate: UInt32, channels: UInt32) {
        soundSource = device
        let name = device.map(name(of:)) ?? String(localized: "Computer")
        sound.open(sampleRate: sampleRate, channels: channels, from: name)
        lockScreen.show(title: String(localized: "Sound from \(name)"), source: "Nexus")
    }

    func soundStopped(_ reason: String) {
        sound.stopped(reason)
        lockScreen.hide()
        soundSource = nil
    }

    func stopSound() {
        stopStream?()
    }

    // MARK: Incoming

    func receive(from id: UUID, feature: String, json: String) {
        let sender = name(of: id)
        let envelope = FeatureWire.envelope(json)
        let kind = envelope?.kind ?? ""
        switch feature {
        case FeatureName.quietMode:
            if quietPeers().contains(id) { quiet.receive(json, from: id) }
        case FeatureName.handoff:
            guard allows(.links, from: id), let open = FeatureWire.decode(HandoffOpen.self, json) else { return }
            // The same links the iPhone sends: the web, mail, a number to call or text. Any other scheme would open
            // straight into another app, so such a "link" lands on the clipboard as text instead.
            let link = open.url.flatMap { HandoffOpen.link(from: $0) }
            if let raw = open.url, let url = link {
                // A link is listed under Share › Links, not in the history of its device.
                remember(HandoffRecord(peerName: sender, incoming: true, shown: raw))
                if isActive() {
                    UIApplication.shared.open(url)
                } else {
                    LocalAlerts.shared.post(link: url, subtitle: String(localized: "From \(sender) · tap to open"))
                }
            } else if let text = open.url ?? open.text {
                remember(HandoffRecord(peerName: sender, incoming: true, shown: text))
                UIPasteboard.general.string = text
                inbox.add(InboxItem(peerId: id, peerName: sender, kind: .text(text), done: true))
            }
        case FeatureName.notifications:
            guard UIDevice.current.userInterfaceIdiom != .pad || allows(.notifications, from: id) else { return }
            if kind == "dismiss", let dismiss = FeatureWire.decode(NotificationDismiss.self, json) {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    inbox.dismissNotification(remoteId: dismiss.id, from: id)
                } else {
                    inbox.dismiss(remoteId: dismiss.id, from: id)
                }
            } else if let post = FeatureWire.decode(NotificationPost.self, json) {
                let item = InboxItem(remoteId: post.id, peerId: id, peerName: sender, kind: .notification(app: post.app, title: post.title, body: post.body), date: UIDevice.current.userInterfaceIdiom == .pad ? Date(timeIntervalSince1970: TimeInterval(post.time)) : Date(), replyable: post.reply == true)
                if UIDevice.current.userInterfaceIdiom == .pad {
                    guard inbox.addNotification(item) else { return }
                    if let code = item.code, inbox.copyCodes { PasteboardAccess.copyCode(code) }
                    if inbox.showBanners { LocalAlerts.shared.post(item, subtitle: sender, code: item.code) }
                } else {
                    inbox.add(item)
                    LocalAlerts.shared.post(item, subtitle: sender)
                }
            }
        case FeatureName.calls:
            guard let dial = FeatureWire.decode(CallDial.self, json) else { return }
            arrive(InboxItem(peerId: id, peerName: sender, kind: .call(number: dial.number, name: dial.name)), openNow: true)
        case FeatureName.messages:
            guard let compose = FeatureWire.decode(MessageCompose.self, json) else { return }
            arrive(InboxItem(peerId: id, peerName: sender, kind: .message(compose)), openNow: true)
        case FeatureName.remoteInput:
            guard trackpadPeer == id else { return }
            if let state = FeatureWire.decode(InputState.self, json) {
                trackpadSpaces = state.spaces == true
                trackpadWindowSwitcher = state.enabled && state.windowSwitcher == true
                trackpadZoom = state.magnify == true
                trackpadReady = state.enabled
                trackpadError = state.enabled ? nil : String(localized: "Trackpad unavailable. Unlock the computer and enable Remote control in Nexus.")
            } else if let error = FeatureWire.decode(FeatureError.self, json) {
                trackpadReady = false
                trackpadError = error.reason
            }
        case FeatureName.deviceControl, FeatureName.mediaControl:
            if kind == "state", let state = FeatureWire.decode(ControlState.self, json) {
                remoteStates[id] = state
            } else if kind == "error", let error = FeatureWire.decode(FeatureError.self, json) {
                remoteErrors[id] = error.reason
            } else if kind == "command" || kind == "state-request" {
                send(FeatureError(feature: feature, requestId: nil, reason: String(localized: "An iPhone is the remote. It is not controlled from a computer.")), to: id)
            }
        case FeatureName.presence:
            presence.receive(json, from: id)
        case FeatureName.photos:
            if ["list", "thumbs", "fetch"].contains(kind) {
                photoSharing.handle(json, kind: kind, from: id, enabled: sharePhotos)
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                phoneReplies.send((id, feature, json))
            }
        case FeatureName.contacts:
            if kind == "list" {
                contactSharing.handle(json, from: id, enabled: shareContacts)
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                phoneReplies.send((id, feature, json))
            }
        case FeatureName.calendar:
            if kind == "list" {
                calendarSharing.handle(json, from: id, enabled: shareCalendar)
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                phoneReplies.send((id, feature, json))
            }
        default:
            break
        }
    }

    /// A call or a message: on screen it opens right away, in the background it waits for a tap.
    private func arrive(_ item: InboxItem, openNow: Bool) {
        inbox.add(item)
        if openNow && isActive() {
            act(item)
        } else {
            LocalAlerts.shared.post(item, subtitle: String(localized: "From \(item.peerName) · tap to open"))
        }
    }

    /// Does what an inbox item asks. iOS shows its own prompt for a call and a ready message for Send.
    func act(_ item: InboxItem) {
        LocalAlerts.shared.remove(item.id)
        switch item.kind {
        case .call(let number, _):
            if PhoneDial.call(number) { inbox.markDone(item.id) }
        case .message(let compose):
            if MessageComposer.available {
                composing = compose
            } else if let url = MessageLink.url(for: compose) {
                UIApplication.shared.open(url)
            }
            inbox.markDone(item.id)
        case .text(let text):
            UIPasteboard.general.string = text
        case .notification:
            break
        }
    }

    // MARK: Sharing permissions

    func setShare(_ feature: String, _ on: Bool) {
        guard on else {
            switch feature {
            case FeatureName.photos: sharePhotos = false
            case FeatureName.contacts: shareContacts = false
            default: shareCalendar = false
            }
            return
        }
        Task {
            switch feature {
            case FeatureName.photos: sharePhotos = await PhotoSharing.requestAccess()
            case FeatureName.contacts: shareContacts = await ContactSharing.requestAccess()
            default: shareCalendar = await CalendarSharing.requestAccess()
            }
        }
    }
}

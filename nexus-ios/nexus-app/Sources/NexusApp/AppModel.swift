import Combine
import SwiftUI
import UIKit

struct ClipboardHistoryItem: Identifiable {
    let id: UUID
    let text: String?
    let image: Data?
    let thumbnail: UIImage?
    let source: String?
    let time: Date?
}

@MainActor
final class AppModel: ObservableObject {
    @Published var devices: [NearbyDevice] = []
    @Published var selectedID: UUID?
    @Published var mediaDevice: UUID?
    @Published var transfers: [UUID: TransferSnapshot] = [:]
    @Published var pairingPrompt: PairingPrompt? {
        didSet {
            // The sheet closed, by Allow, Reject, or a swipe: the next waiting request comes up.
            guard let closed = oldValue, pairingPrompt == nil, pairings.shown?.deviceId == closed.deviceId else { return }
            pairings.drop(closed.deviceId)
            presentNextPairing()
        }
    }
    private var pairings = PairingLine()
    /// The code this device shows while the device it asked decides.
    @Published var pairingCode: PairingCodeNotice?
    @Published var incomingOffer: IncomingOffer? {
        didSet {
            // The sheet closed, by Accept, Decline, or a swipe: the next waiting offer comes up.
            guard incomingOffer == nil, let closed = offers.shown else { return }
            offers.drop(closed.transferId)
            presentNextOffer()
        }
    }
    private var offers = OfferLine()
    @Published var trusted: [TrustedDeviceRecord] = []
    @Published var logs: [String] = []
    @Published var startupError: String?
    @Published var statusMessage: String?
    @Published var sharedFiles: [URL] = []
    @Published private(set) var sharedLinks: [SharedLink] = []
    private var sharedVideos: Set<URL> = []
    @Published var choosingShareTarget = false
    @Published var verboseLogs = false
    @Published var saveDirectory: URL
    /// No folder was chosen yet and the person was not asked: offer the Downloads folder of Files once.
    @Published var askSaveFolder = false
    @Published var deviceName = ""
    @Published var nameDraft = ""
    /// Recent transfers, newest first: at most 25, kept between launches.
    @Published private(set) var recentTransfers: [TransferRecord] = TransferHistory.load()
    /// How loud the microphone hears right now, 0 to 1, while a computer listens.
    @Published private(set) var micLevel: Double = 0
    @Published private(set) var area: AppArea = .devices
    @Published private(set) var pageVisibility = PageVisibility()
    @Published var trusting: UUID?
    /// The windows share the node, but only one visible window presents incoming requests.
    @Published private(set) var presentationWindow: UUID?
    private var visibleWindows = VisibleWindowOrder()
    @Published var trackpadWindow: UUID?
    @Published var displayWindow: UUID?

    @Published var clipboardHistory: [ClipboardHistoryItem] = []
    @Published var cameraConnected = false
    @Published var microphoneConnected = false
    @Published var cameraOn = false
    @Published var microphoneOn = false
    @Published var cameraDetail = String(localized: "Waiting for a PC.")
    @Published var audioDetail = String(localized: "Waiting for a PC.")
    private var cameraCapture: RemoteCameraCapture?
    private var audioCapture: RemoteAudioCapture?
    private var expectVideo = false
    private var expectAudio = false
    private var pendingVideo: (UInt16, UInt16, UInt16)?
    private var pendingAudio = false
    @Published var clipboardEnabled = true {
        didSet {
            guard clipboardEnabled != oldValue else { return }
            UserDefaults.standard.set(clipboardEnabled, forKey: "Nexus.clipboardEnabled")
        }
    }

    private var stoppedTransfers: Set<UUID> = []
    private var loggedProgress: [UUID: Date] = [:]
    private let clipboardHistoryQueue = DispatchQueue(label: "nexus.clipboard.history")
    private var client: NexusClient?
    let features = FeatureHub()
    /// The phone's screen as one more monitor of a computer.
    let display = PhoneDisplay()
    private var dataDirectory = URL(fileURLWithPath: "/")
    @Published private(set) var directOnly = false
    @Published private(set) var directOnlyError = false
    private var directOnlyFlag: URL { dataDirectory.appendingPathComponent("direct-only") }

    func setDirectOnly(_ enabled: Bool) {
        do {
            if enabled {
                try Data().write(to: directOnlyFlag, options: .atomic)
            } else if FileManager.default.fileExists(atPath: directOnlyFlag.path) {
                try FileManager.default.removeItem(at: directOnlyFlag)
            }
            directOnly = enabled
            directOnlyError = false
        } catch {
            directOnlyError = true
        }
    }
    private var deviceDetailFile: URL { dataDirectory.appendingPathComponent("device-details.json") }
    @Published var directConsent: DirectConsent?
    private var directDecision: ((Bool) -> Void)?
    @Published var applePending: UUID? {
        didSet { updateSleep() }
    }
    private var directSend: Task<Void, Never>?
    @Published var directNetwork: DirectNetworkPrompt?
    @Published var hotspotPeer: UUID?
    @Published var hotspotMessage: String?
    private var hotspot: HotspotDirect?
    private var appleDirect: AppleDirect?
    private var radio: BluetoothNearby?
    private var notificationBle: NotificationBleClient?
    private var selfId = UUID()
    private let findAlarm = FindAlarm()
    private var pendingFind = false
    @Published var findPlaying = false
    /// Devices this iPhone rang in the last 20 seconds. Their Find button shows Stop. A stop that comes back from
    /// one of them means its sound was stopped over there, so the button goes back to Find.
    @Published private(set) var findsOut: Set<UUID> = []
    private var findsOutStarted: [UUID: Date] = [:]
    /// The device that started the sound playing on this iPhone now. Stop here sends the stop back to it.
    private var findRinger: UUID?
    @Published private(set) var captureDevice: UUID?
    @Published var deviceDetails: [UUID: DeviceDetails] = [:]
    private var rememberedDevices: [UUID: (device: NearbyDevice, seen: Date)] = [:]
    private var statusAsked: [UUID: Date] = [:]
    private var deviceTimer: Timer?
    private var bridge: LanBridge?
    private var browser: LanBrowser?
    private var advertiser: LanAdvertiser?
    private var pollTimer: Timer?
    private var active = true
    private var fileNames: [UUID: String] = [:]
    private var pendingFileNames: [String] = []
    private var peerNames: [UUID: String] = [:]
    private var started = false
    private var refreshing = false
    private var refreshAgain = false

    init() {
        saveDirectory = Self.restoredSaveDirectory()
        askSaveFolder = UserDefaults.standard.data(forKey: "Nexus.saveBookmark") == nil
            && !UserDefaults.standard.bool(forKey: "Nexus.saveFolderAsked")
        if UserDefaults.standard.object(forKey: "Nexus.clipboardEnabled") != nil {
            clipboardEnabled = UserDefaults.standard.bool(forKey: "Nexus.clipboardEnabled")
        }
        findAlarm.onStop = { [weak self] in
            self?.findPlaying = false
        }
        featureForward = features.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private var featureForward: AnyCancellable?

    var findPeers: [NearbyDevice] {
        devices.filter { $0.trust == .trusted && $0.online && $0.deviceId != selfId }
    }

    func playFind(_ id: UUID) {
        guard id != selfId, let packet = try? client?.sealFind(play: true) else { return }
        let started = Date()
        findsOut.insert(id)
        findsOutStarted[id] = started
        ringEverywhere(id, packet)
        // The other device stops by itself after 20 seconds; the button goes back then too.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.findsOutStarted[id] == started else { return }
            self.findsOut.remove(id)
            self.findsOutStarted[id] = nil
        }
    }

    func stopRemoteFind(_ id: UUID) {
        findsOut.remove(id)
        findsOutStarted[id] = nil
        sendFindStop(id)
    }

    private func sendFindStop(_ id: UUID) {
        guard id != selfId, let packet = try? client?.sealFind(play: false) else { return }
        ringEverywhere(id, packet)
    }

    /// The same signed packet goes over Bluetooth and over the LAN. The first one to arrive starts the sound,
    /// the other is dropped as a repeat.
    private func ringEverywhere(_ id: UUID, _ packet: Data) {
        radio?.ring(device: id, packet: packet)
        let client = client
        Task.detached {
            try? client?.sendFind(packet, to: id)
        }
    }

    func stopLocalFind() {
        pendingFind = false
        findAlarm.stop()
        findPlaying = false
        if let ringer = findRinger {
            findRinger = nil
            sendFindStop(ringer)
        }
    }

    private func receiveFind(_ packet: Data) {
        guard let opened = try? client?.openFindFrom(packet) else { return }
        let (play, sender) = opened
        // A stop from a device this iPhone is ringing: its sound was stopped over there.
        if !play, findsOut.contains(sender) {
            findsOut.remove(sender)
            findsOutStarted[sender] = nil
            return
        }
        if play {
            findRinger = sender
            beginFind()
        } else {
            findRinger = nil
            pendingFind = false
            findAlarm.stop()
            findPlaying = false
        }
    }

    private func beginFind() {
        // A Bluetooth write wakes the app in the background for a few seconds. Start the sound right then;
        // the audio background mode keeps it playing. If iOS still refuses, play it when Nexus opens.
        // iOS ends the process when a background task outlives its time, so it ends when iOS says time is up,
        // or after the 21 seconds the alarm needs to get going, whichever comes first.
        findHold.end()
        findHold.begin("Nexus find device")
        findPlaying = findAlarm.play()
        pendingFind = !findPlaying && !active
        let hold = findHold
        DispatchQueue.main.asyncAfter(deadline: .now() + 21) {
            hold.end()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        importSharedVideos(recovering: true)
        if let container = PhoneSoundShare.container {
            SharedLinks.discardPresented(in: container)
        }
        importSharedLinks()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support")
        let ownDirectory = support.appendingPathComponent("Nexus", isDirectory: true)
        // The broadcast extension that sends the iPhone's sound uses the same identity and trusted devices,
        // so they live in the app group when it is signed. Without it the app keeps its own folder.
        var dataDirectory = ownDirectory
        if let group = PhoneSoundShare.group, let shared = PhoneSoundShare.adopt(from: ownDirectory) {
            NexusClient.setKeychainGroup(group)
            dataDirectory = shared
        }
        self.dataDirectory = dataDirectory
        directOnly = FileManager.default.fileExists(atPath: directOnlyFlag.path)
        loadClipboardHistory()
        deviceDetails = DeviceDetailStore.read(from: deviceDetailFile)
        do {
            let client = try NexusClient(
                dataDirectory: dataDirectory,
                deviceName: UIDevice.current.name,
                saveDirectory: saveDirectory,
                autoAcceptPairing: false,
                autoAcceptFiles: false,
                loopbackOnly: false
            )
            let tabletCapabilities = UIDevice.current.userInterfaceIdiom == .pad ? ["phone-client"] : []
            try client.setCapabilities((["file-transfer", "clipboard", "device-context", "battery", "find-device"] + FeatureHub.capabilities + tabletCapabilities).joined(separator: ","))
            UIDevice.current.isBatteryMonitoringEnabled = true
            client.deliverOnMain = true
            client.onEvent = { [weak self] event in
                Task { @MainActor in
                    self?.apply(event)
                }
            }
            client.onMedia = { [weak self] event in
                Task { @MainActor in
                    self?.applyMedia(event)
                }
            }
            try client.start()
            self.client = client
            bindFeatures(client)
            let identity = try client.identity()
            selfId = identity.id
            PhoneSoundShare.deviceName = identity.name
            deviceName = identity.name
            if nameDraft.isEmpty {
                nameDraft = deviceName
            }
            let radio = BluetoothNearby()
            radio.onFind = { [weak self, weak client] packet in
                guard packet.starts(with: DesktopQuietPacket.marker) else {
                    self?.receiveFind(packet)
                    return
                }
                guard let self, self.features.quiet.enabled, let client,
                      let (sender, state) = DesktopQuietPacket.open(packet, now: UInt64(Date().timeIntervalSince1970), key: {
                          try? client.udpKey(client.resolvePresence($0), context: $1)
                      }), let json = FeatureWire.encode(state) else { return }
                self.features.quiet.receive(json, from: client.resolvePresence(sender))
            }
            radio.onNearby = { [weak client] sighting in
                try? client?.noteNearbyAt(
                    id: sighting.id,
                    name: sighting.name,
                    platform: sighting.platform,
                    fingerprint: "",
                    hosts: sighting.hosts,
                    listenPort: sighting.listenPort,
                    source: .bluetooth
                )
            }
            radio.presence = { [weak client] in client?.presenceID() }
            radio.resolve = { [weak client] id in client?.resolvePresence(id) ?? id }
            radio.onDesktopLink = { [weak self] id in
                Task { @MainActor in
                    guard let self, self.features.quiet.enabled, self.features.quiet.isTrusted(id) else { return }
                    let quiet = self.features.quiet
                    let previous = quiet.bluetoothState
                    await quiet.refreshFilter()
                    // A change already went to every peer. Replay an unchanged state on reconnect.
                    if let state = quiet.bluetoothState, state == previous {
                        self.sendDesktopQuiet(state, to: id)
                    }
                }
            }
            appleDirect = AppleDirect(core: client, directOnly: directOnly)
            let hotspot = HotspotDirect(core: client)
            hotspot.busy = { [weak self] in
                guard let self else { return true }
                return !self.active || self.transfersRunning || self.features.sound.playing ||
                    self.cameraCapture != nil || self.audioCapture != nil || self.display.showing != nil
            }
            hotspot.changed = { [weak self] id, message in
                self?.hotspotPeer = id
                self?.hotspotMessage = message
            }
            self.hotspot = hotspot
            hotspot.showNetwork = { [weak self] in self?.directNetwork = $0 }
            hotspot.radio.confirmIncoming = { [weak self] id, decision in self?.confirmDirect(id, decision) ?? decision(false) }
            hotspot.radio.appleApprove = { [weak self] id, decision in self?.confirmDirect(id, decision) ?? decision(false) }
            hotspot.radio.appleAccepted = { [weak self] id in self?.appleDirect?.allow(id); self?.refresh() }
            hotspot.radio.paired = { [weak self] peer in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.trusting == peer {
                        self.trusting = nil
                        self.statusMessage = nil
                    }
                    self.refresh()
                }
            }
            radio.direct = hotspot.radio
            radio.start(name: identity.name, listenPort: client.listeningPort)
            self.radio = radio
            do {
                let phone = UIDevice.current.userInterfaceIdiom == .phone
                let notifications = NotificationBleClient()
                notifications.quietOnly = phone
                notifications.quietState = { [weak self] in self?.features.quiet.bluetoothState }
                features.quiet.sendBluetooth = { [weak self, weak notifications] state in
                    notifications?.sendQuiet(state)
                    self?.sendDesktopQuiet(state)
                }
                notifications.presence = { [weak client] in client?.presenceID() }
                notifications.resolve = { [weak client] id in client?.resolvePresence(id) ?? id }
                notifications.key = { [weak client] id, context in try? client?.udpKey(id, context: context) }
                notifications.onMessage = { [weak self] id, json in
                    guard let self, let envelope = FeatureWire.envelope(json) else { return }
                    if envelope.feature == FeatureName.quietMode, envelope.kind == "state" {
                        self.features.quiet.receive(json, from: id)
                        return
                    }
                    guard !phone, envelope.feature == FeatureName.notifications,
                          ["post", "dismiss"].contains(envelope.kind) else { return }
                    self.features.receive(from: id, feature: FeatureName.notifications, json: json)
                }
                features.quiet.onEnabled = { [weak self] enabled in
                    if !enabled { self?.radio?.clearQuiet() }
                    self?.updateBluetoothPeers()
                }
                notifications.onConnected = { [weak self] count in
                    self?.features.quiet.bluetoothConnected = count > 0
                    if !phone { self?.features.inbox.bluetoothConnected = count > 0 }
                }
                let ids = (try? client.trusted())?.filter { $0.state == .trusted && $0.platform == "android" }.map(\.id) ?? []
                notifications.start(trusted: phone && !features.quiet.enabled ? [] : Set(ids))
                notificationBle = notifications
            }
            let directPeer: ((Data) -> Bool)?
            if directOnly {
                directPeer = { [weak hotspot] address in hotspot?.acceptsMedia(from: address) == true }
            } else {
                directPeer = nil
            }
            let bridge = LanBridge(localPort: client.listeningPort, directPeer: directPeer)
            let advertiser = directOnly ? nil : LanAdvertiser()
            advertiser?.presence = { [weak client] in client?.presenceID() }
            bridge.onReady = { [weak self] port in
                try? self?.client?.setServicePort(port)
                self?.radio?.updateListenPort(port)
                advertiser?.publish(name: identity.name, port: port)
            }
            bridge.start()
            self.bridge = bridge
            self.advertiser = advertiser
            if !directOnly {
                let browser = LanBrowser(selfId: identity.id)
                browser.onPeer = { [weak self] id, name, platform, fingerprint, hosts, listen in
                    try? self?.client?.noteNearbyAt(
                        id: id,
                        name: name,
                        platform: platform,
                        fingerprint: fingerprint,
                        hosts: hosts,
                        listenPort: listen,
                        source: .lan
                    )
                }
                browser.start()
                self.browser = browser
            }
            refresh()
            beginPolling()
        } catch {
            startupError = (error as? NexusError)?.userMessage ?? String(localized: "Nexus could not start.")
        }
    }

    private func bindFeatures(_ client: NexusClient) {
        display.key = { [weak client] id, context in try? client?.udpKey(id, context: context) }
        display.presence = { [weak client] in client?.presenceID() }
        display.resolve = { [weak client] id in client?.resolvePresence(id) ?? id }
        display.onShowingChanged = { [weak self] in
            // The window shows the full-screen monitor from this model, so it has to hear the change.
            self?.objectWillChange.send()
            self?.updateSleep()
        }
        features.devices = { [weak self] in self?.devices ?? [] }
        features.quiet.isTrusted = { [weak client] peer in
            (try? client?.trusted())?.contains { $0.id == peer && $0.state == .trusted } == true
        }
        features.isActive = { [weak self] in self?.active ?? false }
        features.deliver = { [weak self, weak client] json, id in
            guard let client else { return false }
            do {
                try client.sendFeature(json, to: id)
                return true
            } catch {
                self?.record("[FEATURE] \((error as? NexusError)?.userMessage ?? "send failed")")
                return false
            }
        }
        features.writeInput = { [weak client] json, id in
            await Task.detached {
                guard let client else { return false }
                do { try client.writeInput(json, to: id); return true } catch { return false }
            }.value
        }
        features.sendFile = { [weak client] url, id in
            Task.detached {
                guard let client else { return }
                if let peer = try? client.connectDevice(id) {
                    _ = try? client.sendFile(path: url.path, to: peer)
                }
                try? FileManager.default.removeItem(at: url)
            }
        }
        features.stopStream = { [weak client] in client?.stopStream() }
        features.start()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.phoneLocked = true
                // A computer whose link closed is connected again by the send; iOS keeps the app up meanwhile.
                self.presenceHold.begin("Nexus presence")
                self.features.presenceChanged(.locked)
                self.presenceHold.end()
            }
        }
        center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.phoneLocked = false
                self.features.presenceChanged(self.active ? .active : .background)
            }
        }
    }

    /// Swiping home suspends the process and closes its sockets. Leave the radio
    /// and the one-second poll quiet until the screen is back. The network is
    /// opened again only after a real background, so a notification shade does
    /// not tear the session down.
    private var wasBackground = false
    /// Background handling that waits while the camera or microphone runs. Notification Center comes as
    /// .background too, so a short look at it must not end the capture.
    private var pendingBackground: DispatchWorkItem?
    private static let captureGrace: TimeInterval = 20
    /// The time iOS gives off screen to a file transfer that is still running, about half a minute. When it runs
    /// out, Nexus goes quiet the way it does with nothing running.
    private let transferHold = BackgroundHold()
    private let receivedPhotos = ReceivedPhotos()
    /// The few seconds a Find device alarm gets after a Bluetooth write wakes the app.
    private let findHold = BackgroundHold()
    /// The seconds iOS gives to tell every computer that the phone locked. The lock comes after the app went to
    /// the background and closed its connections; without them only a computer whose link was still open (a Mac)
    /// heard it, and Linux kept showing the phone as in the background.
    private let presenceHold = BackgroundHold()
    /// From "protected data will become unavailable" until it is available again. iOS moves the app to inactive and
    /// then to the background right after the lock, while the data still counts as available: those changes used to
    /// send "active" and "background" over the "locked" just sent.
    private var phoneLocked = false

    private var transfersRunning: Bool {
        transfers.values.contains { $0.phase.keepsAppAwake }
    }

    func sceneChanged(to phase: ScenePhase) {
        features.presenceChanged(PhonePresence.state(phase: phase, protectedDataAvailable: !phoneLocked && UIApplication.shared.isProtectedDataAvailable))
        switch phase {
        case .background:
            // iOS stops the network of an app off screen: the computer removes its monitor at once rather than
            // after 10 seconds of silence.
            display.disconnect()
            pendingBackground?.cancel()
            let goBackground = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingBackground = nil
                self.wasBackground = true
                self.leaveForeground()
                if self.hotspot?.awaitingSettings != true { self.hotspot?.stop() }
                self.appleDirect?.stop()
                self.browser?.stop()
                self.advertiser?.stop()
                self.bridge?.suspend()
            }
            if features.sound.playing || audioCapture != nil || transfersRunning {
                // A computer's sound keeps playing, and the microphone keeps going to the computer, under the
                // audio background mode. Their connections must stay open, so Nexus goes quiet only when both ended.
                // A file transfer keeps its connection too, for as long as iOS lets the app finish it.
                pendingBackground = goBackground
                if transfersRunning {
                    transferHold.begin("Nexus file transfer") { [weak self] in
                        self?.settleBackground(ignoringTransfers: true)
                    }
                }
                if cameraCapture != nil {
                    // iOS pauses the camera of an app that is off screen. A short look away keeps it; a longer
                    // one stops the camera alone and leaves the microphone running.
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureGrace) { [weak self] in
                        guard let self, self.pendingBackground === goBackground, self.cameraCapture != nil,
                              UIApplication.shared.applicationState == .background else { return }
                        self.stopCamera(detail: String(localized: "Stopped: iOS pauses the camera while Nexus is off screen."))
                        self.settleBackground()
                    }
                }
            } else if cameraCapture != nil {
                // iOS pauses the camera until the app is back. Stop it only if the app stays away.
                pendingBackground = goBackground
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureGrace, execute: goBackground)
            } else {
                goBackground.perform()
            }
        case .inactive:
            // Notification Center, Control Center, and an incoming call banner make the app inactive while it stays
            // on screen, and the camera and microphone keep running there. Leaving the screen comes as .background.
            break
        case .active:
            notificationBle?.resume()
            receivedPhotos.importWhenActive()
            if started {
                importSharedVideos()
                importSharedLinks()
            }
            if let pending = pendingBackground {
                // Back before the grace ran out: nothing was stopped. The camera encoder may be gone, though.
                pending.cancel()
                pendingBackground = nil
                transferHold.end()
                cameraCapture?.restartEncoder()
                return
            }
            guard started else { return }
            let suspended = wasBackground
            wasBackground = false
            if active && !suspended { hotspot?.poll() }
            guard !active || suspended else { return }
            active = true
            if suspended {
                client?.refreshDiscovery()
                bridge?.restart()
                browser?.restart()
            }
            radio?.resume()
            hotspot?.poll()
            beginPolling()
            refresh()
            if pendingFind {
                beginFind()
            }
        @unknown default:
            leaveForeground()
        }
    }

    private func sendDesktopQuiet(_ state: QuietState, to target: UUID? = nil) {
        guard let client, let radio, let presence = client.presenceID(),
              let peers = try? client.trusted() else { return }
        for peer in peers where peer.state == .trusted && (target == nil || target == peer.id)
            && (peer.platform == "windows" || peer.platform == "linux") {
            guard let key = try? client.udpKey(peer.id, context: DesktopQuietPacket.toDesktop),
                  let packet = DesktopQuietPacket.seal(state, presence: presence, now: FeatureWire.now(), key: key) else { continue }
            radio.sendQuiet(device: peer.id, packet: packet)
        }
    }

    private func leaveForeground() {
        guard started, active else { return }
        active = false
        pollTimer?.invalidate()
        pollTimer = nil
        radio?.pause()
        stopPhoneMedia()
        findAlarm.stop()
        findPlaying = false
    }

    private func beginPolling() {
        pollTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        pollTimer = timer
    }

    func setWindow(_ id: UUID, visible: Bool) {
        visibleWindows.set(id, visible: visible)
        if presentationWindow != visibleWindows.first {
            presentationWindow = visibleWindows.first
        }
    }

    /// Explicit actions open their sheets in the window that initiated them unless another request is on screen.
    func preferWindow(_ id: UUID) {
        guard pairingPrompt == nil, pairingCode == nil, incomingOffer == nil, !askSaveFolder,
              !choosingShareTarget, features.composing == nil else { return }
        visibleWindows.prefer(id)
        if presentationWindow != visibleWindows.first {
            presentationWindow = visibleWindows.first
        }
    }

    func customizePages(_ change: (inout PageVisibility) -> Void) {
        var visibility = pageVisibility
        change(&visibility)
        visibility.save()
        pageVisibility = visibility
        if !visibility.allows(area) {
            selectArea(visibility.entry(for: AppTab(area)) ?? .devices)
        }
    }

    func selectArea(_ area: AppArea, fromDevice id: UUID? = nil) {
        guard pageVisibility.allows(area) else { return }
        if let id {
            switch area {
            case .fileTransfer: selectedID = id
            case .remote: features.remoteSelection = id
            default: break
            }
        }
        if AppTab(area) == .media, id != nil || AppTab(self.area) != .media {
            mediaDevice = id
        }
        self.area = area
        watchDeviceDetails()
    }

    var localDevice: DeviceDetails { DeviceFacts.details() }

    var deviceRows: [DeviceDetailRow] {
        let live = devices.filter { $0.trust == .trusted && $0.online && $0.deviceId != selfId }
        var rows = live.map { device in
            DeviceDetailRow(
                id: device.deviceId,
                name: device.deviceName,
                shares: deviceCardChoice(
                    capabilities: device.capabilities.map(\.rawValue),
                    hasSavedDetails: deviceDetails[device.deviceId] != nil
                ) != .withheld,
                details: deviceDetails[device.deviceId]
            )
        }
        let shown = Set(rows.map(\.id))
        for record in trusted where record.state == .trusted && record.deviceId != selfId && !shown.contains(record.deviceId) {
            guard let details = deviceDetails[record.deviceId] else { continue }
            rows.append(DeviceDetailRow(id: record.deviceId, name: record.deviceName, shares: true, details: details))
        }
        return rows
    }

    private func watchDeviceDetails() {
        deviceTimer?.invalidate()
        deviceTimer = nil
        guard [.devices, .device, .findDevice].contains(area) else { return }
        requestDeviceDetails()
        deviceTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.requestDeviceDetails()
            }
        }
    }

    private func asksForDetails(_ device: NearbyDevice) -> Bool {
        guard device.trust == .trusted, device.online, device.deviceId != selfId else { return false }
        return deviceCardChoice(capabilities: device.capabilities.map(\.rawValue), hasSavedDetails: false) == .waiting
    }

    private func requestDeviceDetails() {
        let now = Date()
        for device in devices where asksForDetails(device) {
            statusAsked[device.deviceId] = now
            try? client?.requestDeviceStatus(from: device.deviceId)
        }
    }

    private func requestFreshDeviceDetails() {
        let now = Date()
        for device in devices where asksForDetails(device) {
            let age = deviceDetails[device.deviceId].map { now.timeIntervalSince($0.updated) }
            let asked = statusAsked[device.deviceId].map { now.timeIntervalSince($0) } ?? .infinity
            let due = age == nil || (age ?? 0) >= 30
            if due && asked >= 2 {
                statusAsked[device.deviceId] = now
                try? client?.requestDeviceStatus(from: device.deviceId)
            }
        }
    }

    /// Whether a refresh left the device list as it was. `lastSeen` is set anew on every refresh and is not
    /// drawn, so it does not count.
    private static func sameDevices(_ old: [NearbyDevice], _ new: [NearbyDevice]) -> Bool {
        old.count == new.count && zip(old, new).allSatisfy { previous, current in
            var current = current
            current.lastSeen = previous.lastSeen
            return previous == current
        }
    }

    /// Whether a refresh left the trusted devices as they were. `updatedAt` is set anew on every refresh and is
    /// not drawn, so it does not count.
    private static func sameTrusted(_ old: [TrustedDeviceRecord], _ new: [TrustedDeviceRecord]) -> Bool {
        old.count == new.count && zip(old, new).allSatisfy { previous, current in
            var current = current
            current.updatedAt = previous.updatedAt
            return previous == current
        }
    }

    private func retainDevices(_ live: [NearbyDevice]) -> [NearbyDevice] {
        let now = Date()
        let liveIds = Set(live.map(\.deviceId))
        var kept: [NearbyDevice] = []
        for device in live {
            var current = device
            if let previous = rememberedDevices[device.deviceId]?.device,
               previous.capabilities.contains("device-context"),
               !current.capabilities.contains("device-context") {
                current.capabilities = previous.capabilities
            }
            kept.append(current)
            rememberedDevices[device.deviceId] = (current, now)
        }
        let forgotten = rememberedDevices.keys.filter { !liveIds.contains($0) }
        for id in forgotten {
            rememberedDevices.removeValue(forKey: id)
        }
        for record in trusted where record.state == .trusted && record.deviceId != selfId && !liveIds.contains(record.deviceId) {
            kept.append(offlineDevice(record))
        }
        return kept
    }

    private func offlineDevice(_ record: TrustedDeviceRecord) -> NearbyDevice {
        NearbyDevice(
            deviceId: record.deviceId,
            deviceName: record.deviceName,
            platform: record.platform,
            protocolVersion: 1,
            publicKeyX963: record.publicKeyFingerprint,
            capabilities: [],
            transports: [],
            trust: .trusted,
            online: false
        )
    }

    private func replyToDeviceStatus(from id: UUID) {
        let facts = DeviceFacts.current()
        try? client?.replyDeviceStatus(to: id, model: facts.model, system: facts.system, percent: facts.percent, state: facts.state)
    }

    func applyMedia(_ event: NexusMediaEvent) {
        switch event {
        case .opened(let device, let video, let audio, let maxWidth, let maxHeight, let maxFps):
            captureDevice = device
            beginPhoneMedia(video: video, audio: audio, maxWidth: Int(maxWidth), maxHeight: Int(maxHeight), maxFps: Int(maxFps))
        case .stopped(_):
            captureDevice = nil
            releaseCaptures()
            cameraOn = false
            microphoneOn = false
            cameraConnected = false
            microphoneConnected = false
            if cameraDetail == String(localized: "Starting…") || cameraDetail == String(localized: "Connected.") {
                cameraDetail = String(localized: "Not connected.")
            }
            if audioDetail == String(localized: "Starting…") || audioDetail == String(localized: "Connected.") {
                audioDetail = String(localized: "Not connected.")
            }
        case .keyframeWanted:
            cameraCapture?.requestKeyframe()
        case .streamOpened(let device, let sampleRate, let channels):
            features.soundOpened(from: device, sampleRate: sampleRate, channels: channels)
        case .streamAudio(_, let bytes):
            features.sound.push(bytes)
        case .streamStopped(let reason):
            features.soundStopped(reason)
            settleBackground()
        default:
            break
        }
    }

    /// Off screen, Nexus stays awake only for a computer's sound or the microphone. Once neither runs, it goes
    /// quiet the way it does when it leaves the screen with nothing on.
    private func settleBackground(ignoringTransfers: Bool = false) {
        defer {
            if ignoringTransfers || !transfersRunning {
                transferHold.end()
            }
        }
        guard let pending = pendingBackground, !active || UIApplication.shared.applicationState == .background else { return }
        guard !features.sound.playing, audioCapture == nil, cameraCapture == nil || ignoringTransfers else { return }
        guard ignoringTransfers || !transfersRunning else { return }
        pendingBackground = nil
        pending.perform()
        pending.cancel()
    }

    func stopCamera(detail: String = String(localized: "Stopped.")) {
        cameraCapture?.stop()
        cameraCapture = nil
        cameraOn = false
        cameraConnected = false
        cameraDetail = detail
        expectVideo = false
        pendingVideo = nil
        updateSleep()
        guard audioCapture == nil else {
            publishReady()
            return
        }
        client?.stopMedia()
    }

    func stopMicrophone(detail: String = String(localized: "Stopped.")) {
        audioCapture?.stop()
        audioCapture = nil
        micLevel = 0
        microphoneOn = false
        microphoneConnected = false
        audioDetail = detail
        expectAudio = false
        pendingAudio = false
        updateSleep()
        if cameraCapture == nil {
            client?.stopMedia()
        } else {
            publishReady()
        }
        settleBackground()
    }

    func stopPhoneMedia(detail: String = String(localized: "Stopped.")) {
        let live = cameraCapture != nil || audioCapture != nil || cameraConnected || microphoneConnected
        releaseCaptures()
        cameraOn = false
        microphoneOn = false
        cameraConnected = false
        microphoneConnected = false
        guard live else { return }
        if expectVideo {
            cameraDetail = detail
        }
        if expectAudio {
            audioDetail = detail
        }
        expectVideo = false
        expectAudio = false
        client?.stopMedia()
        settleBackground()
    }

    private func beginPhoneMedia(video: Bool, audio: Bool, maxWidth: Int, maxHeight: Int, maxFps: Int) {
        releaseCaptures()
        record("[FEATURE] \([video ? "camera" : nil, audio ? "microphone" : nil].compactMap { $0 }.joined(separator: " and ")) asked by a computer")
        expectVideo = video
        expectAudio = audio
        cameraOn = false
        microphoneOn = false
        cameraConnected = video
        microphoneConnected = audio
        cameraDetail = video ? String(localized: "Starting…") : String(localized: "Not connected.")
        audioDetail = audio ? String(localized: "Starting…") : String(localized: "Not connected.")
        let client = client
        if video {
            let capture = RemoteCameraCapture()
            cameraCapture = capture
            capture.start(maxWidth: maxWidth, maxHeight: maxHeight, maxFps: maxFps, send: { flags, timestamp, bytes in
                try? client?.sendMedia(video: true, flags: flags, timestampUs: timestamp, bytes: bytes)
            }, ready: { [weak self, weak capture] width, height, fps in
                Task { @MainActor in
                    guard let self, let capture, self.cameraCapture === capture else { return }
                    self.pendingVideo = (width, height, fps)
                    self.cameraOn = width > 0 && height > 0
                    self.cameraDetail = String(localized: "Connected.")
                    self.publishReady()
                }
            }, failed: { [weak self, weak capture] message in
                Task { @MainActor in
                    guard let self, let capture, self.cameraCapture === capture else { return }
                    self.stopPhoneMedia(detail: message)
                }
            })
        }
        if audio {
            let capture = RemoteAudioCapture()
            audioCapture = capture
            let blocks = LevelTicker()
            capture.start(send: { [weak self, weak capture] timestamp, bytes in
                try? client?.sendMedia(video: false, flags: 0, timestampUs: timestamp, bytes: bytes)
                // Five 20 ms blocks a reading: the bar moves ten times a second without redrawing on every block.
                guard blocks.tick() else { return }
                let level = MicLevel.of(bytes)
                Task { @MainActor in
                    if let capture, self?.audioCapture === capture { self?.micLevel = level }
                }
            }, ready: { [weak self, weak capture] in
                Task { @MainActor in
                    guard let self, let capture, self.audioCapture === capture else { return }
                    self.pendingAudio = true
                    self.microphoneOn = true
                    self.audioDetail = String(localized: "Connected.")
                    self.publishReady()
                }
            }, failed: { [weak self, weak capture] message in
                Task { @MainActor in
                    guard let self, let capture, self.audioCapture === capture else { return }
                    self.stopPhoneMedia(detail: message)
                }
            })
        }
        updateSleep()
    }

    var trackpadOpen = false { didSet { updateSleep() } }

    private func updateSleep() {
        UIApplication.shared.isIdleTimerDisabled = trackpadOpen || cameraCapture != nil || audioCapture != nil ||
            display.showing != nil || applePending != nil
    }

    private func publishReady() {
        if expectVideo, pendingVideo == nil { return }
        if expectAudio, !pendingAudio { return }
        let video = pendingVideo ?? (0, 0, 0)
        try? client?.mediaReady(
            width: video.0,
            height: video.1,
            fps: video.2,
            sampleRate: expectAudio ? 48_000 : 0,
            channels: expectAudio ? 1 : 0
        )
    }

    private func releaseCaptures() {
        cameraCapture?.stop()
        audioCapture?.stop()
        cameraCapture = nil
        audioCapture = nil
        pendingVideo = nil
        pendingAudio = false
        micLevel = 0
        updateSleep()
    }

    func pasteClipboard() {
        guard let payload = PasteboardAccess.paste() else {
            statusMessage = String(localized: "Copy text or a photo first, then paste.")
            return
        }
        switch payload {
        case .text(let text):
            sendClipboard(text)
        case .image(let data):
            sendClipboardImage(data)
        }
    }

    func sendClipboard(_ text: String, remember: Bool = true) {
        guard clipboardEnabled else { return }
        let targets = clipboardTargets()
        guard !targets.isEmpty else {
            statusMessage = clipboardUnavailable()
            return
        }
        guard !text.isEmpty, text.utf8.count <= 200 * 1024 * 1024 else {
            statusMessage = String(localized: "That text is too long to sync.")
            return
        }
        if remember { rememberClipboardText(text) }
        statusMessage = nil
        for device in targets {
            let deviceId = device.deviceId
            let client = client
            Task.detached {
                do {
                    guard let client else { return }
                    do {
                        try client.sendClipboard(text, to: deviceId)
                    } catch let error as NexusError {
                        guard Self.shouldReconnect(error) else { throw error }
                        let peer = try client.connectDevice(deviceId)
                        try client.sendClipboard(text, to: peer)
                    }
                } catch {
                    let message = (error as? NexusError)?.userMessage ?? String(localized: "The clipboard could not be sent.")
                    await MainActor.run { self.statusMessage = message }
                }
            }
        }
    }

    func sendClipboardImage(_ data: Data, remember: Bool = true) {
        guard clipboardEnabled else { return }
        let targets = clipboardTargets()
        guard !targets.isEmpty else {
            statusMessage = clipboardUnavailable()
            return
        }
        guard !data.isEmpty, data.count <= 200 * 1024 * 1024 else {
            statusMessage = String(localized: "That photo is too large to sync.")
            return
        }
        if remember { rememberClipboardImage(data) }
        statusMessage = nil
        for device in targets {
            let deviceId = device.deviceId
            let client = client
            let bytes = data
            Task.detached {
                do {
                    guard let client else { return }
                    do {
                        try client.sendClipboardImage(bytes, to: deviceId)
                    } catch let error as NexusError {
                        guard Self.shouldReconnect(error) else { throw error }
                        let peer = try client.connectDevice(deviceId)
                        try client.sendClipboardImage(bytes, to: peer)
                    }
                } catch {
                    let message = (error as? NexusError)?.userMessage ?? String(localized: "The photo could not be sent.")
                    await MainActor.run { self.statusMessage = message }
                }
            }
        }
    }

    func copyClipboardItem(_ id: UUID) {
        guard let index = clipboardHistory.firstIndex(where: { $0.id == id }) else { return }
        let item = clipboardHistory[index]
        if index != 0 {
            var next = clipboardHistory
            next.remove(at: index)
            next.insert(item, at: 0)
            clipboardHistory = next
            saveClipboardHistory()
        }
        statusMessage = nil
        if let image = item.image, !image.isEmpty {
            PasteboardAccess.writeImage(image)
            sendClipboardImage(image, remember: false)
        } else if let text = item.text, !text.isEmpty {
            PasteboardAccess.writeText(text)
            sendClipboard(text, remember: false)
        }
    }

    func deleteClipboardItem(_ id: UUID) {
        clipboardHistory.removeAll { $0.id == id }
        saveClipboardHistory()
    }

    func clearClipboardHistory() {
        clipboardHistory.removeAll()
        saveClipboardHistory()
    }

    func sendDropped(urls: [URL], to recipient: UUID) {
        guard devices.contains(where: { $0.deviceId == recipient && $0.trust == .trusted && $0.canSendFiles }) else {
            urls.forEach(SendFileStaging.remove)
            statusMessage = String(localized: "The device is not available.")
            return
        }
        send(urls: urls, to: recipient)
    }

    func send(urls: [URL], to recipient: UUID?, importedVideos: Set<URL> = []) {
        guard !urls.isEmpty,
              let device = devices.first(where: { $0.deviceId == recipient }),
              device.canSendFiles else { return }
        if device.lanService == nil {
            // Hold the importer grants across the system Wi-Fi prompt and the
            // trip to Settings. Do not start a transfer until the route exists.
            guard directSend == nil, hotspotPeer == nil || hotspotPeer == recipient,
                  applePending == nil || applePending == recipient else {
                statusMessage = String(localized: "Finish the active session before changing Wi-Fi.")
                urls.forEach { url in
                    if importedVideos.contains(url) { SharedVideos.remove(url) }
                    else { SendFileStaging.remove(url) }
                }
                return
            }
            let id = device.deviceId
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            statusMessage = String(localized: "Waiting for the other device to allow this connection.")
            if hotspotPeer == nil && applePending == nil { toggleDirect(id) }
            directSend = Task { @MainActor in
                defer {
                    scoped.forEach { $0.stopAccessingSecurityScopedResource() }
                    directSend = nil
                }
                let end = Date().addingTimeInterval(140)
                while !Task.isCancelled && Date() < end {
                    if let ready = devices.first(where: { $0.deviceId == id && $0.trust == .trusted && $0.canSendFiles && $0.lanService != nil }) {
                        send(urls: urls, to: ready.deviceId, importedVideos: importedVideos)
                        return
                    }
                    guard hotspotPeer == id || applePending == id || refreshing else { break }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                urls.forEach { url in
                    if importedVideos.contains(url) { SharedVideos.remove(url) }
                    else { SendFileStaging.remove(url) }
                }
                statusMessage = Task.isCancelled ? nil : (hotspotMessage ?? String(localized: "The device is no longer available for Nexus Direct."))
            }
            return
        }
        statusMessage = nil
        TransferChime.sending()
        let deviceId = device.deviceId
        let deviceName = device.deviceName
        // An unconfirmed device takes files without pairing: connecting first would ask both people to pair.
        let confirmed = device.trust == .trusted
        record("[TRANSFER] sending \(urls.count) item(s) to \(deviceName)\(device.trust == .trusted ? "" : " (not confirmed)")")
        for url in urls {
            let imported = importedVideos.contains(url)
            // The importer revokes the file when this function returns, so the
            // access has to start here, before the copy moves to the background.
            let scoped = url.startAccessingSecurityScopedResource()
            let placeholder = UUID()
            let fileName = url.lastPathComponent
            transfers[placeholder] = snapshot(
                id: placeholder,
                peer: deviceName,
                file: fileName,
                done: 0,
                total: 0,
                speed: 0,
                eta: nil,
                phase: .requested,
                status: String(localized: "Connecting")
            )
            let client = client
            Task.detached { [weak self] in
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    if imported { SharedVideos.remove(url) }
                }
                do {
                    guard let client else { throw NexusError.io(String(localized: "Nexus is not running.")) }
                    let stored = imported ? url : Self.materialize(url)
                    defer { if !imported { SendFileStaging.remove(stored) } }
                    await MainActor.run {
                        self?.pendingFileNames.append(fileName)
                        self?.peerNames[deviceId] = deviceName
                    }
                    let peer = confirmed ? try client.connectDevice(deviceId) : deviceId
                    _ = try client.sendFile(path: stored.path, to: peer)
                    await MainActor.run {
                        guard let self else { return }
                        let started = self.transfers.contains { $0.key != placeholder && $0.value.fileName == fileName }
                        if started {
                            self.transfers.removeValue(forKey: placeholder)
                        }
                        self.refresh()
                    }
                } catch {
                    let message = (error as? NexusError)?.userMessage ?? String(localized: "The file could not be sent.")
                    await MainActor.run {
                        guard let self else { return }
                        if message == "cancelled" {
                            self.transfers.removeValue(forKey: placeholder)
                            return
                        }
                        if var row = self.transfers[placeholder] {
                            row.phase = .failed
                            row.statusText = message
                            self.transfers[placeholder] = row
                        }
                        self.statusMessage = message
                        self.record("[ERROR] sending \(fileName) failed: \(message)")
                    }
                }
            }
        }
    }

    func dismiss(_ transferId: UUID) {
        guard transfers[transferId]?.phase.isTerminal == true else { return }
        transfers.removeValue(forKey: transferId)
        fileNames.removeValue(forKey: transferId)
        stoppedTransfers.remove(transferId)
    }

    func cancel(_ transferId: UUID) {
        stoppedTransfers.insert(transferId)
        client?.cancelTransfer(transferId)
        if offers.holds(transferId) {
            withdrawOffer(transferId)
            try? client?.decideTransfer(id: transferId, accept: false)
        }
        update(transferId, phase: .cancelled, status: String(localized: "Cancelled"))
        record("[TRANSFER] cancelled")
    }

    func copyDirectPassword(_ id: UUID) -> Bool {
        hotspot?.copyPassword(id) == true
    }

    func confirmDirectNetwork(_ id: UUID) {
        guard directNetwork?.id == id else { return }
        hotspot?.poll(confirmedNetwork: id)
    }

    func cancelDirectNetwork() {
        directSend?.cancel()
        hotspot?.stop()
    }

    struct DirectConsent: Identifiable {
        let id: UUID
        let name: String
    }

    private func confirmDirect(_ id: UUID, _ decision: @escaping (Bool) -> Void) {
        guard active, directConsent == nil,
              let device = trusted.first(where: { $0.deviceId == id && $0.state == .trusted }) else {
            decision(false); return
        }
        directConsent = DirectConsent(id: id, name: device.deviceName)
        directDecision = decision
        DispatchQueue.main.asyncAfter(deadline: .now() + 22) { [weak self] in
            if self?.directConsent?.id == id { self?.decideDirect(false) }
        }
    }

    func decideDirect(_ approved: Bool) {
        let decision = directDecision
        directDecision = nil
        directConsent = nil
        decision?(approved)
    }

    func toggleDirect(_ id: UUID) {
        if hotspotPeer == id { cancelDirectNetwork(); return }
        guard let device = devices.first(where: { $0.deviceId == id }), device.trust == .trusted,
              device.online, device.transports.contains(.bluetooth), device.lanService == nil,
              applePending == nil else { return }
        guard let client, let radio else { return }
        let plan = client.directPlan(id)
        if plan == .apple {
            applePending = id
            radio.requestDirect(DirectRequest(core: client, peer: id, apple: true), windows: false) { [weak self] ok in
                guard let self else { return }
                if ok {
                    self.appleDirect?.allow(id)
                    self.waitForAppleDirect(id, deadline: Date().addingTimeInterval(25))
                } else {
                    self.applePending = nil
                    self.hotspotMessage = String(localized: "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")
                }
            }
        } else if plan == .join || plan == .joinWindows {
            hotspot?.request(id, windows: plan == .joinWindows, bluetooth: radio)
        } else if plan == .lan || plan == .connected {
            refresh()
        } else {
            hotspotMessage = String(localized: "The device is no longer available for Nexus Direct.")
        }
    }

    private func waitForAppleDirect(_ id: UUID, deadline: Date) {
        guard applePending == id else { return }
        refresh()
        if devices.first(where: { $0.deviceId == id })?.lanService != nil {
            applePending = nil
            hotspotMessage = nil
        } else if Date() >= deadline {
            applePending = nil
            hotspotMessage = String(localized: "The peer-to-peer Wi-Fi connection timed out. Keep Nexus open on both devices.")
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.waitForAppleDirect(id, deadline: deadline)
            }
        }
    }

    func trustDevice(_ id: UUID) {
        guard trusting == nil else { return }
        let device = devices.first(where: { $0.deviceId == id })
        let bleOnly = device?.trust == .unknown && device?.online == true &&
            device?.transports.contains(.bluetooth) == true && device?.lanService == nil
        if bleOnly, let client, let radio {
            trusting = id
            statusMessage = String(localized: "Waiting for the other device to allow this connection.")
            radio.requestPair(id, core: client) { [weak self] ok, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.trusting = nil
                    if ok {
                        self.statusMessage = nil
                        self.refresh()
                    } else {
                        self.statusMessage = String(localized: "The device could not be confirmed.")
                    }
                }
            }
            return
        }
        trusting = id
        statusMessage = String(localized: "Waiting for the other device to allow this connection.")
        let client = client
        Task.detached {
            do {
                guard let client else { return }
                _ = try client.connectDevice(id)
                await MainActor.run {
                    self.trusting = nil
                    self.statusMessage = nil
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.trusting = nil
                    self.statusMessage = (error as? NexusError)?.userMessage ?? String(localized: "The device could not be trusted.")
                    self.record("[ERROR] pairing failed: \((error as? NexusError)?.userMessage ?? "\(error)")")
                }
            }
        }
    }

    func allowPairing() {
        guard let id = pairingPrompt?.deviceId else { return }
        let name = pairingPrompt?.deviceName ?? "this device"
        let reason = UIDevice.current.userInterfaceIdiom == .pad
            ? String(localized: "Allow \(name) to pair with this iPad.")
            : String(localized: "Allow \(name) to pair with this iPhone.")
        DeviceApproval.confirm(reason: reason) { [weak self] ok, message in
            guard let self else { return }
            if let message {
                self.statusMessage = message
            }
            guard ok else { return }
            // The request may have been withdrawn, and the next one shown, while the person confirmed.
            if self.pairingPrompt?.deviceId == id {
                self.pairingPrompt = nil
            }
            self.statusMessage = nil
            self.record("[PAIRING] allowed \(name)")
            try? self.client?.decidePairing(device: id, accept: true)
        }
    }

    /// Stops waiting on this screen. The other device still decides; its answer arrives later or times out.
    func dismissPairingCode() {
        pairingCode = nil
    }

    func rejectPairing() {
        guard let id = pairingPrompt?.deviceId else { return }
        record("[PAIRING] declined \(pairingPrompt?.deviceName ?? "a device")")
        pairingPrompt = nil
        try? client?.decidePairing(device: id, accept: false)
    }

    /// Shows the next pairing request once the sheet of the last one has gone.
    private func presentNextPairing() {
        guard let next = pairings.shown else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pairingPrompt == nil, self.pairings.shown == next else { return }
            self.pairingPrompt = next
        }
    }

    /// Shows the next offer once the sheet of the last one has gone.
    private func presentNextOffer() {
        guard let next = offers.shown else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.incomingOffer == nil, self.offers.shown == next else { return }
            self.incomingOffer = next
        }
    }

    /// The offer is no longer wanted: off the screen if it is there, out of the line if it waits.
    private func withdrawOffer(_ transferId: UUID) {
        if incomingOffer?.transferId == transferId {
            incomingOffer = nil
        } else {
            offers.drop(transferId)
        }
    }

    func acceptIncoming() {
        guard let id = incomingOffer?.transferId else { return }
        record("[TRANSFER] accepted \(incomingOffer?.files.first?.filename ?? "file") from \(incomingOffer?.peerName ?? "a device")")
        try? client?.setSaveDirectory(saveDirectory)
        incomingOffer = nil
        try? client?.decideTransfer(id: id, accept: true)
    }

    func declineIncoming() {
        guard let id = incomingOffer?.transferId else { return }
        record("[TRANSFER] declined \(incomingOffer?.files.first?.filename ?? "file") from \(incomingOffer?.peerName ?? "a device")")
        incomingOffer = nil
        try? client?.decideTransfer(id: id, accept: false)
    }

    func chooseSaveDirectory(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        if let data = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: "Nexus.saveBookmark")
        }
        saveDirectory = url
        try? client?.setSaveDirectory(url)
        keepSaveFolder()
    }

    /// The question about the folder is answered: it is not asked again.
    func keepSaveFolder() {
        UserDefaults.standard.set(true, forKey: "Nexus.saveFolderAsked")
        askSaveFolder = false
    }

    func removeTrusted(_ id: UUID) {
        record("[PAIRING] removed \(nameOf(id))")
        if let client, (try? client.removeTrust(id)) != nil {
            features.resetPermissions(for: id)
        }
        refresh()
    }

    func blockTrusted(_ id: UUID) {
        record("[PAIRING] blocked \(nameOf(id))")
        if let client, (try? client.block(id)) != nil {
            features.resetPermissions(for: id)
        }
        refresh()
    }

    func renameDevice(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try client?.rename(trimmed)
            deviceName = trimmed
            nameDraft = trimmed
            radio?.rename(trimmed)
            advertiser?.rename(trimmed)
        } catch {
            statusMessage = (error as? NexusError)?.userMessage ?? String(localized: "The name could not be saved.")
        }
    }

    var visibleTransfers: [TransferSnapshot] {
        let values = Array(transfers.values)
        return values.filter { !$0.phase.isTerminal } + values.filter(\.phase.isTerminal).suffix(4)
    }

    func refresh() {
        guard let client else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        Task.detached { [weak self, client] in
            let found = try? client.devices()
            let records = try? client.trusted()
            await MainActor.run {
                guard let self else { return }
                self.refreshing = false
                self.applyRefresh(found: found, records: records)
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refresh()
                }
            }
        }
    }

    private func applyRefresh(
        found: [NexusDevice]?,
        records: [(id: UUID, name: String, fingerprint: String, state: NexusTrust, platform: String)]?
    ) {
        // A refresh runs every second. Writing a list that did not change redrew the whole window each time,
        // about 35 ms on the main thread, so only a change is written.
        if let found {
            if active { hotspot?.poll(); appleDirect?.update(found) }
            if active, trusting == nil, let client, let radio, hotspot?.radio.canPair?() == true,
               found.contains(where: { $0.bluetooth && $0.trust == .unknown }),
               let seen = client.presenceRefreshCandidate() {
                radio.requestPair(seen, core: client, refresh: true) { [weak self] ok, _ in
                    Task { @MainActor in if ok { self?.refresh() } }
                }
            }
            display.directPorts = Dictionary(uniqueKeysWithValues: found.compactMap { device in
                appleDirect?.desktopPort(device.id).map { (device.id, $0) }
            })
            let next = retainDevices(found.map(nearbyDevice))
            if !Self.sameDevices(devices, next) {
                devices = next
                display.setComputers(next.filter { device in
                    device.trust == .trusted && device.online
                        && [.macos, .windows, .linux].contains(device.platform)
                }.map { (id: $0.deviceId, name: $0.deviceName, host: $0.lanService?.host ?? "") })
            }
            for device in found {
                peerNames[device.id] = device.name
            }
            if active, let container = PhoneSoundShare.container {
                // The extension cannot restart an app-owned loopback bridge.
                let peers = found.filter {
                    $0.trust == .trusted && $0.online && $0.lan && !$0.host.isEmpty && $0.host != "127.0.0.1" && $0.port != 0
                }.map {
                    SharedPeer(id: $0.id, name: $0.name, platform: $0.platform, host: $0.host,
                               port: $0.port, capabilities: $0.capabilities)
                }.sorted { $0.id.uuidString < $1.id.uuidString }
                if !peers.isEmpty {
                    try? SharedPeerCache.save(peers, in: container)
                } else if let records {
                    // If discovery has just restarted, retain last-known addresses only for devices still trusted.
                    let trusted = Set(records.filter { $0.state == .trusted }.map(\.id))
                    try? SharedPeerCache.save(SharedPeerCache.load(in: container).filter { trusted.contains($0.id) }, in: container)
                }
            }
        }
        if let records {
            let next = records.map { record in
                TrustedDeviceRecord(
                    deviceId: record.id,
                    deviceName: record.name,
                    platform: DevicePlatform(rawValue: record.platform)
                        ?? devices.first { $0.deviceId == record.id }?.platform
                        ?? .macos,
                    publicKeyFingerprint: hexData(record.fingerprint),
                    certificateFingerprint: Data(),
                    state: TrustState(rawValue: record.state.rawValue) ?? .unknown
                )
            }
            if !Self.sameTrusted(trusted, next) {
                trusted = next
                updateBluetoothPeers()
            }
        }
        deliverSharedFiles()
        requestFreshDeviceDetails()
        features.updateSoundTarget()
        features.checkSending()
    }

    /// Route and last measured latency for a device page, read off the UI thread.
    func connectionInfo(_ id: UUID) async -> DeviceConnectionInfo? {
        guard let client else { return nil }
        let quality = await Task.detached { client.quality(id) }.value
        return quality.map(Self.mapConnection)
    }

    /// Connects the session if needed and pings the device, off the UI thread.
    func measureConnection(_ id: UUID) async -> DeviceConnectionInfo? {
        guard let client else { return nil }
        let quality = await Task.detached { try? client.measureQuality(id) }.value
        return quality.map(Self.mapConnection)
    }

    private static func mapConnection(_ quality: NexusConnectionQuality) -> DeviceConnectionInfo {
        DeviceConnectionInfo(
            route: quality.route.rawValue,
            direct: quality.direct,
            rttMs: quality.rttMs,
            resumes: quality.resumes
        )
    }

    /// A file handed over from the system share sheet.
    func acceptShared(_ url: URL) {
        guard url.isFileURL else { return }
        selectArea(.fileTransfer)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let stored = Self.materialize(url)
        guard FileManager.default.fileExists(atPath: stored.path) else {
            statusMessage = String(localized: "That file could not be opened.")
            return
        }
        if !sharedFiles.contains(where: { $0.path == stored.path }) {
            sharedFiles.append(stored)
        }
        deliverSharedFiles()
    }

    func importSharedLinks() {
        guard let container = PhoneSoundShare.container else { return }
        features.importSharedHandoffHistory(in: container)
        let pending = SharedLinks.pending(in: container)
        guard pending != sharedLinks else { return }
        sharedLinks = pending
        if !pending.isEmpty { selectArea(.handoff) }
    }

    func markSharedLinksPresented() {
        SharedLinks.markPresented(sharedLinks)
    }

    func sendSharedLink(_ link: SharedLink, to peer: FeaturePeer) -> Bool {
        guard sharedLinks.contains(link),
              features.handoffPeers().contains(where: { $0.id == peer.id }) else { return false }
        guard features.sendHandoff(HandoffOpen(url: link.url.absoluteString), to: peer) else { return false }
        return discardSharedLink(link)
    }

    @discardableResult
    func discardSharedLink(_ link: SharedLink) -> Bool {
        do {
            try SharedLinks.remove(link)
            sharedLinks.removeAll { $0.id == link.id }
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func discardSharedLinks() -> Bool {
        for link in sharedLinks {
            discardSharedLink(link)
        }
        return sharedLinks.isEmpty
    }

    private func importSharedVideos(recovering: Bool = false) {
        guard let container = PhoneSoundShare.container else { return }
        let receipts = SharedVideos.sentRecords(in: container)
        if !receipts.isEmpty {
            let records = receipts.map(\.record)
            let ids = Set(records.map(\.id))
            let combined = records + recentTransfers.filter { !ids.contains($0.id) }
            recentTransfers = Array(combined.sorted { $0.date > $1.date }.prefix(TransferHistory.limit))
            TransferHistory.save(recentTransfers)
            for receipt in receipts { try? FileManager.default.removeItem(at: receipt.file) }
        }
        let files = SharedVideos.takePending(in: container, recovering: recovering)
        guard !files.isEmpty else { return }
        sharedVideos.formUnion(files)
        sharedFiles.append(contentsOf: files)
        selectArea(.fileTransfer)
        deliverSharedFiles()
    }

    func markSharedFilesPresented() {
        SharedVideos.markPresented(sharedVideos)
    }

    func sendShared(to id: UUID) {
        guard devices.contains(where: { $0.deviceId == id && $0.canSendFiles }) else { return }
        selectedID = id
        let urls = sharedFiles
        let imported = sharedVideos
        sharedFiles = []
        sharedVideos = []
        deliverSharedFiles()
        send(urls: urls, to: id, importedVideos: imported)
    }

    @discardableResult
    func discardSharedFiles() -> Bool {
        for file in sharedFiles {
            if sharedVideos.contains(file) {
                do {
                    try SharedVideos.discard(file)
                } catch {
                    continue
                }
                sharedVideos.remove(file)
            } else {
                // Only delete an owned temporary copy, never the user's original document.
                SendFileStaging.remove(file)
            }
            sharedFiles.removeAll { $0 == file }
        }
        deliverSharedFiles()
        return sharedFiles.isEmpty
    }

    private func deliverSharedFiles() {
        let hasPendingFiles = !sharedFiles.isEmpty
        if choosingShareTarget != hasPendingFiles {
            choosingShareTarget = hasPendingFiles
        }
    }

    private func rememberClipboardText(_ text: String, from peer: UUID? = nil) {
        let source = clipboardSource(peer)
        if clipboardHistory.first?.image == nil, clipboardHistory.first?.text == text, clipboardHistory.first?.source == source { return }
        var next = clipboardHistory
        next.insert(ClipboardHistoryItem(id: UUID(), text: text, image: nil, thumbnail: nil, source: source, time: Date()), at: 0)
        clipboardHistory = Self.trimmed(next)
        saveClipboardHistory()
    }

    private func rememberClipboardImage(_ data: Data, from peer: UUID? = nil) {
        let source = clipboardSource(peer)
        if let latest = clipboardHistory.first?.image, latest == data, clipboardHistory.first?.source == source { return }
        var next = clipboardHistory
        next.insert(ClipboardHistoryItem(id: UUID(), text: nil, image: data, thumbnail: PasteboardAccess.thumbnail(data), source: source, time: Date()), at: 0)
        clipboardHistory = Self.trimmed(next)
        saveClipboardHistory()
    }

    private func clipboardSource(_ peer: UUID?) -> String? {
        guard let peer else { return deviceName.isEmpty ? String(localized: "This device") : deviceName }
        return devices.first { $0.deviceId == peer }?.deviceName
            ?? trusted.first { $0.deviceId == peer }?.deviceName
            ?? String(localized: "Device")
    }

    private struct StoredClipboardItem: Codable {
        var text: String?
        var image: String?
        var source: String?
        var time: Date?
    }

    private struct StoredClipboardCopy: Sendable {
        var id: UUID
        var text: String?
        var image: Data?
        var source: String?
        var time: Date?
    }

    private func loadClipboardHistory() {
        let index = dataDirectory.appendingPathComponent("clipboard-history/index.json")
        guard let data = try? Data(contentsOf: index),
              let records = try? JSONDecoder().decode([StoredClipboardItem].self, from: data) else { return }
        let directory = index.deletingLastPathComponent()
        var items: [ClipboardHistoryItem] = []
        for record in records.prefix(10) {
            if let name = record.image, name == (name as NSString).lastPathComponent {
                let file = directory.appendingPathComponent(name)
                guard let png = try? Data(contentsOf: file), !png.isEmpty else { continue }
                items.append(ClipboardHistoryItem(id: UUID(), text: nil, image: png, thumbnail: PasteboardAccess.thumbnail(png), source: record.source, time: record.time))
            } else if let text = record.text, !text.isEmpty {
                items.append(ClipboardHistoryItem(id: UUID(), text: text, image: nil, thumbnail: nil, source: record.source, time: record.time))
            }
        }
        clipboardHistory = items
    }

    private func saveClipboardHistory() {
        let copies = clipboardHistory.prefix(10).map { StoredClipboardCopy(id: $0.id, text: $0.text, image: $0.image, source: $0.source, time: $0.time) }
        let directory = dataDirectory.appendingPathComponent("clipboard-history", isDirectory: true)
        clipboardHistoryQueue.async {
            Self.writeClipboardHistory(copies, to: directory)
        }
    }

    nonisolated private static func writeClipboardHistory(_ copies: [StoredClipboardCopy], to directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var records: [StoredClipboardItem] = []
            var keep = Set<String>()
            for copy in copies {
                if let image = copy.image, !image.isEmpty {
                    let name = "\(copy.id.uuidString).png"
                    try image.write(to: directory.appendingPathComponent(name), options: .atomic)
                    records.append(StoredClipboardItem(text: nil, image: name, source: copy.source, time: copy.time))
                    keep.insert(name)
                } else if let text = copy.text, !text.isEmpty {
                    records.append(StoredClipboardItem(text: text, image: nil, source: copy.source, time: copy.time))
                }
            }
            let data = try JSONEncoder().encode(records)
            try data.write(to: directory.appendingPathComponent("index.json"), options: .atomic)
            if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "png" && !keep.contains(file.lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        } catch {
        }
    }

    private static func trimmed(_ items: [ClipboardHistoryItem]) -> [ClipboardHistoryItem] {
        items.count > 10 ? Array(items.prefix(10)) : items
    }

    /// Clipboard travels on the file connection, so a trusted device that is only nearby has nowhere to send.
    func clipboardTargets() -> [NearbyDevice] {
        devices.filter { device in
            device.trust == .trusted
                && device.online
                && device.transports.contains(.localNetwork)
                && device.lanService?.host?.isEmpty == false
                && (device.lanService?.port ?? 0) != 0
                && features.allows(.clipboard, from: device.deviceId)
        }
    }

    private func clipboardUnavailable() -> String {
        if devices.contains(where: { $0.trust == .trusted }) {
            return String(localized: "No trusted computer is on this network.")
        }
        return String(localized: "Confirm a device on the Confirm devices page first.")
    }

    nonisolated private static func shouldReconnect(_ error: NexusError) -> Bool {
        switch error {
        case .invalidArgument(let message), .io(let message):
            return message.contains("not connected") || message.contains("session closed")
        default:
            return false
        }
    }

    nonisolated private static func materialize(_ url: URL) -> URL {
        (try? SendFileStaging.keep(url)) ?? url
    }

    private static func restoredSaveDirectory() -> URL {
        if let data = UserDefaults.standard.data(forKey: "Nexus.saveBookmark") {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = url.startAccessingSecurityScopedResource()
                return url
            }
        }
        // Documents is shared with the Files app, so received files can be found there.
        SavedFiles.moveOldDownloads()
        let documents = SavedFiles.documents
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return documents
    }

    private func apply(_ event: NexusEventModel) {
        switch event {
        case .deviceFound(let id, let name, let platform):
            record("[DISCOVERY] \(name) · \(platform)")
            refresh()
            features.greet(id)
        case .deviceLost(let id):
            if features.trackpadPeer == id {
                features.trackpadReady = false
                features.trackpadError = String(localized: "Connection lost.")
            }
            record("[DISCOVERY] \(peerNames[id] ?? "A device") left")
            refresh()
        case .pairingCompleted(let id):
            record("[PAIRING] \(peerNames[id] ?? "Device") connected")
            if pairingCode?.deviceId == id {
                pairingCode = nil
            }
            refresh()
        case .pairingCode(let id, let name, let platform, let code):
            record("[PAIRING] waiting for \(name) to allow, code \(code)")
            pairingCode = PairingCodeNotice(deviceId: id, deviceName: name, platform: platform, code: code)
        case .pairingRejected(let id):
            if pairingCode?.deviceId == id {
                pairingCode = nil
            }
            if pairingPrompt?.deviceId == id {
                pairingPrompt = nil
            } else {
                pairings.drop(id)
            }
        case .trustChanged(let id, let state):
            record("[PAIRING] \(peerNames[id] ?? "Device") is \(state)")
            refresh()
        case .pairingRequested(let id, let name, let platform, let fingerprint, let code):
            record("[PAIRING] \(name) wants to connect")
            pairings.add(PairingPrompt(deviceId: id, deviceName: name, platform: platform, fingerprintHex: fingerprint, code: code))
            if pairingPrompt == nil || pairingPrompt?.deviceId == id, pairings.shown?.deviceId == id {
                pairingPrompt = pairings.shown
            }
        case .transferRequested(let peer, let transfer, let fileName, let bytes, let senderName):
            fileNames[transfer] = fileName
            peerNames[peer] = devices.first { $0.deviceId == peer }?.deviceName ?? peerNames[peer] ?? (senderName.isEmpty ? String(localized: "Device") : senderName)
            record("[TRANSFER] incoming \(fileName)")
            TransferChime.receiving()
            offers.add(IncomingOffer(
                transferId: transfer,
                peerName: peerNames[peer] ?? String(localized: "Device"),
                peerId: peer,
                files: [IncomingFile(index: 0, filename: fileName, size: Int64(bytes), mimeType: "application/octet-stream")]
            ))
            if incomingOffer == nil, offers.shown?.transferId == transfer {
                incomingOffer = offers.shown
            }
            transfers[transfer] = snapshot(id: transfer, peer: peerNames[peer] ?? "", file: fileName, done: 0, total: bytes, speed: 0, eta: nil, phase: .waitingForAcceptance, status: String(localized: "Waiting"), direction: .incoming)
        case .transferProgress(let progress):
            if stoppedTransfers.contains(progress.id) || transfers[progress.id]?.phase.isTerminal == true {
                return
            }
            let existing = transfers[progress.id]
            let file: String
            if !progress.fileName.isEmpty {
                file = progress.fileName
                fileNames[progress.id] = file
            } else if let known = fileNames[progress.id] {
                file = known
            } else if !pendingFileNames.isEmpty {
                file = pendingFileNames.removeFirst()
                fileNames[progress.id] = file
            } else {
                file = existing?.fileName ?? String(localized: "File")
            }
            // A trusted device sends without asking, so its name may not be known yet: the confirmed list keeps it.
            let known = peerNames[progress.peerID].flatMap { $0.isEmpty ? nil : $0 }
                ?? devices.first { $0.deviceId == progress.peerID }.map(\.deviceName)
                ?? trusted.first { $0.deviceId == progress.peerID }.map(\.deviceName)
            let peer = known.flatMap { $0.isEmpty ? nil : $0 } ?? existing?.peerName ?? ""
            let direction = existing?.direction ?? .outgoing
            transfers[progress.id] = snapshot(
                id: progress.id,
                peer: peer,
                file: file,
                done: progress.bytesDone,
                total: progress.bytesTotal,
                speed: Double(progress.speedBytesPerSecond),
                eta: progress.etaMilliseconds >= 0 ? Double(progress.etaMilliseconds) / 1000 : nil,
                phase: .transferring,
                status: direction == .incoming ? String(localized: "Receiving") : String(localized: "Sending"),
                direction: direction
            )
            let stale = transfers.compactMap { key, row in
                key != progress.id && row.fileName == file && row.phase == .requested ? key : nil
            }
            for key in stale {
                transfers.removeValue(forKey: key)
            }
        case .transferCompleted(let id, _, let paths):
            if stoppedTransfers.contains(id) { return }
            record("[TRANSFER] completed \(fileNames[id] ?? "file")")
            // Only a received transfer has saved paths. A trusted device sends without asking, so the
            // transfer may not have been marked incoming yet.
            if !paths.isEmpty {
                transfers[id]?.direction = .incoming
                transfers[id]?.savedPaths = paths
                receivedPhotos.enqueue(paths)
            }
            let incoming = transfers[id]?.direction == .incoming
            update(id, phase: .completed, status: String(localized: "Completed"))
            if let finished = transfers[id] { rememberTransfer(finished) }
            if incoming {
                TransferChime.received()
            } else {
                TransferChime.sent()
            }
            refresh()
            settleBackground()
        case .transferFailed(let id, let message):
            withdrawOffer(id)
            if stoppedTransfers.contains(id) {
                update(id, phase: .cancelled, status: String(localized: "Cancelled"))
                settleBackground()
                return
            }
            record("[ERROR] \(message)")
            update(id, phase: .failed, status: message)
            statusMessage = message
            settleBackground()
        case .transferCancelled(let id):
            withdrawOffer(id)
            stoppedTransfers.insert(id)
            record("[TRANSFER] cancelled \(fileNames[id] ?? "file")")
            update(id, phase: .cancelled, status: String(localized: "Cancelled"))
            settleBackground()
        case .error(let message):
            if !message.isEmpty {
                record("[ERROR] \(message)")
            }
        case .clipboard(let id, let text):
            record("[FEATURE] clipboard from \(nameOf(id))")
            guard clipboardEnabled, features.allows(.clipboard, from: id) else { break }
            PasteboardAccess.writeText(text)
            rememberClipboardText(text, from: id)
        case .find(_, let packet):
            receiveFind(packet)
        case .clipboardImage(let id, let path):
            let url = URL(fileURLWithPath: path)
            defer { try? FileManager.default.removeItem(at: url) }
            guard clipboardEnabled, features.allows(.clipboard, from: id) else { break }
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                PasteboardAccess.writeImage(data)
                rememberClipboardImage(data, from: id)
            }
        case .deviceStatusRequested(let id):
            replyToDeviceStatus(from: id)
        case .deviceStatus(let id, let model, let system, let state, let percent):
            let value = percent == UInt64.max ? nil : Int(percent)
            deviceDetails[id] = DeviceDetails(model: DeviceFacts.present(model), system: system, percent: value, state: state, updated: Date())
            DeviceDetailStore.write(deviceDetails, to: deviceDetailFile)
        case .feature(let id, let feature, let json):
            features.receive(from: id, feature: feature, json: json)
        case .other:
            break
        }
    }

    private static let logClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func nameOf(_ id: UUID) -> String {
        devices.first { $0.deviceId == id }?.deviceName ?? trusted.first { $0.deviceId == id }?.deviceName ?? "a device"
    }

    /// A finished transfer goes to Recent transfers: from which device to which, and when.
    private func rememberTransfer(_ snapshot: TransferSnapshot) {
        let localName = UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "This iPad") : String(localized: "This iPhone")
        let here = deviceName.isEmpty ? localName : deviceName
        let peer = snapshot.peerName.isEmpty ? String(localized: "Device") : snapshot.peerName
        let incoming = snapshot.direction == .incoming
        recentTransfers = TransferHistory.add(recentTransfers, TransferRecord(
            id: snapshot.id,
            file: snapshot.fileName,
            from: incoming ? peer : here,
            to: incoming ? here : peer,
            date: Date(),
            incoming: incoming
        ))
        TransferHistory.save(recentTransfers)
    }

    private func updateBluetoothPeers() {
        let enabled = UIDevice.current.userInterfaceIdiom == .pad || features.quiet.enabled
        notificationBle?.updateTrusted(enabled ? Set(trusted.filter { $0.state == .trusted && $0.platform == .android }.map(\.deviceId)) : [])
    }

    private func record(_ line: String) {
        logs.append("\(Self.logClock.string(from: Date()))  \(line)")
        if logs.count > 400 {
            logs.removeFirst(logs.count - 400)
        }
    }

    private func update(_ id: UUID, phase: TransferPhase, status: String) {
        if var existing = transfers[id] {
            existing.phase = phase
            existing.statusText = status
            if phase == .completed {
                existing.bytesDone = existing.bytesTotal
            }
            transfers[id] = existing
        }
    }

    private func snapshot(id: UUID, peer: String, file: String, done: UInt64, total: UInt64, speed: Double, eta: Double?, phase: TransferPhase, status: String, direction: TransferDirection = .outgoing) -> TransferSnapshot {
        TransferSnapshot(
            id: id,
            peerName: peer,
            direction: direction,
            fileName: file,
            bytesDone: Int64(done),
            bytesTotal: Int64(total),
            phase: phase,
            speedBytesPerSecond: speed,
            etaSeconds: eta,
            statusText: status
        )
    }

    private func nearbyDevice(_ device: NexusDevice) -> NearbyDevice {
        var transports = Set<TransportKind>()
        let direct = client?.directActive(device.id) == true
        if direct || appleDirect?.owns(device) == true { transports.insert(.direct) }
        if direct || device.lan, !device.host.isEmpty, device.port != 0 {
            transports.insert(.localNetwork)
        }
        if device.bluetooth {
            transports.insert(.bluetooth)
        }
        return NearbyDevice(
            deviceId: device.id,
            deviceName: device.name,
            platform: DevicePlatform(rawValue: device.platform) ?? .macos,
            protocolVersion: 1,
            publicKeyX963: Data(device.fingerprint.utf8),
            capabilities: device.capabilities.map { Capability(rawValue: $0) },
            transports: transports,
            lanService: (direct || device.lan) && !device.host.isEmpty ? LANService(name: device.name, type: "_nexus._tcp", domain: "local.", host: device.host, port: device.port) : nil,
            trust: TrustState(rawValue: device.trust.rawValue) ?? .unknown,
            online: device.online
        )
    }
}

private func hexData(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
        if let byte = UInt8(hex[index..<next], radix: 16) {
            data.append(byte)
        }
        index = next
    }
    return data
}

/// One background task that ends exactly once: when its work is done, or when iOS says the time is up. A task
/// that outlives its time makes iOS end the whole process.
@MainActor
final class BackgroundHold {
    private var task: UIBackgroundTaskIdentifier = .invalid

    func begin(_ name: String, expired: @escaping @MainActor () -> Void = {}) {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                expired()
                self?.end()
            }
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// Counts audio blocks off the main thread, so the level is read once every few blocks.
private final class LevelTicker: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func tick() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count % 5 == 0
    }
}

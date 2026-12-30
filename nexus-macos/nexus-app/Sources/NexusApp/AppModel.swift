import AppKit
import Combine
import NexusClipboardSync
import NexusCore
import NexusDeviceContext
import NexusSecureApproval
import NexusSharedPointer
import NexusFFI
import NexusDirect
import NexusFeatureMenu
import NexusFileTransfer
import NexusFindDevice
import NexusMediaStreaming
import NexusRemoteAudio
import NexusRemoteCamera
import NexusWeb
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var devices: [NearbyDevice] = []
    @Published var selectedID: UUID?
    @Published var transfers: [UUID: TransferSnapshot] = [:]
    /// Update quits Nexus: a transfer or the phone camera or microphone would stop. The shared screen is
    /// DesktopController's and is asked by the Settings page.
    var updateWouldInterrupt: Bool {
        transfers.values.contains { !$0.phase.isTerminal }
            || cameraConnection != String(localized: "Not connected")
            || audioConnection != String(localized: "Not connected")
    }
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
    private var stoppedTransfers: Set<UUID> = []
    private var loggedProgress: [UUID: Date] = [:]
    @Published var startupError: String?
    /// The error line pages show. It hides itself after a while, or with its close button.
    @Published var statusMessage: String? {
        didSet {
            statusTimer?.cancel()
            guard let shown = statusMessage else { return }
            let work = DispatchWorkItem { [weak self] in
                if self?.statusMessage == shown { self?.statusMessage = nil }
            }
            statusTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
        }
    }
    private var statusTimer: DispatchWorkItem?

    func clearStatus() {
        statusMessage = nil
    }
    @Published var verboseLogs = false
    @Published var saveDirectory: URL
    @Published var deviceName = ""
    @Published var nameDraft = ""
    @Published private(set) var area: AppArea = .devices
    @Published private(set) var pageVisibility = PageVisibility()

    func customizePages(_ change: (inout PageVisibility) -> Void) {
        var visibility = pageVisibility
        change(&visibility)
        visibility.save()
        pageVisibility = visibility
        if !visibility.shows(area) {
            selectArea(visibility.tabs(in: AppSection.of(area)).first?.areas.first ?? .devices)
        }
    }
    /// The device open on the Devices page, or nil for the list of devices.
    @Published var deviceDetail: UUID?
    /// The device each section works with, picked in the toolbar ("Share", "Screen", "Phone", "Media"). Kept across launches.
    @Published var sectionTargets: [String: UUID] = AppModel.storedTargets() {
        didSet { UserDefaults.standard.set(sectionTargets.mapValues(\.uuidString), forKey: "Nexus.sectionTargets") }
    }

    private static func storedTargets() -> [String: UUID] {
        let stored = UserDefaults.standard.dictionary(forKey: "Nexus.sectionTargets") as? [String: String] ?? [:]
        return stored.compactMapValues(UUID.init(uuidString:))
    }
    @Published var trusting: UUID?
    @Published var plannedFeature: PlannedFeature?
    @Published var clipboardText = ""
    @Published var clipboardPreview: Data?
    @Published var clipboardHistory: [ClipboardHistoryItem] = []
    private let clipboardHistoryQueue = DispatchQueue(label: "nexus.clipboard.history")
    @Published var pointerNeighbors: [PointerNeighbor] = []
    @Published var pointerAnnounced: Set<UUID> = []
    @Published var pointerTarget: UUID?
    @Published var pointerAway = false
    @Published var pointerNeedsAccessibility = false
    @Published var sharedPointerEnabled = false {
        didSet {
            guard sharedPointerEnabled != oldValue else { return }
            UserDefaults.standard.set(sharedPointerEnabled, forKey: "Nexus.sharedPointerEnabled")
            if !sharedPointerEnabled { sharedKeyboardEnabled = false }
            syncPointer()
        }
    }
    /// Where the other computer stands next to this screen, kept across launches. A choice made here goes to the
    /// other computer, which shows it mirrored; a later choice made there comes back the same way.
    @Published var pointerSide: PointerSide = PointerSide(rawValue: UserDefaults.standard.string(forKey: "Nexus.pointerSide") ?? "") ?? .automatic {
        didSet {
            guard pointerSide != oldValue else { return }
            UserDefaults.standard.set(pointerSide.rawValue, forKey: "Nexus.pointerSide")
            if !adoptingPlace {
                pointerSideStamp = PointerPlace.now()
            }
            UserDefaults.standard.set(Int(pointerSideStamp), forKey: "Nexus.pointerSideStamp")
            pointer.setSide(pointerSide)
            if !adoptingPlace {
                features.repeatPresence(to: placeReceivers())
            }
        }
    }
    /// When `pointerSide` was chosen, here or on the other computer; 0 before anyone chose.
    private var pointerSideStamp = UInt32(clamping: UserDefaults.standard.integer(forKey: "Nexus.pointerSideStamp"))
    private var adoptingPlace = false
    @Published var sharedKeyboardEnabled = false {
        didSet {
            guard sharedKeyboardEnabled != oldValue else { return }
            UserDefaults.standard.set(sharedKeyboardEnabled, forKey: "Nexus.sharedKeyboardEnabled")
            pointer.setKeyboard(sharedPointerEnabled && sharedKeyboardEnabled)
        }
    }
    @Published var clipboardEnabled = true {
        didSet {
            guard clipboardEnabled != oldValue else { return }
            UserDefaults.standard.set(clipboardEnabled, forKey: "Nexus.clipboardEnabled")
            syncWebAccess()
            syncClipboardWatch()
        }
    }
    @Published var cameraSelection: UUID?
    @Published var audioSelection: UUID?
    @Published private(set) var pendingMedia: UUID?
    @Published var cameraConnection = String(localized: "Not connected")
    @Published var audioConnection = String(localized: "Not connected")
    private var mediaAttempt = 0
    private var lastVideo = Date.distantPast
    private var cameraSilence: DispatchWorkItem?
    @Published var cameraState = String(localized: "Off")
    /// A browser is sending its camera or microphone to this Mac as Nexus Camera/Microphone.
    @Published var browserCameraActive = false
    @Published var browserMicrophoneActive = false
    /// Why the camera or the microphone did not start, shown under its row on its Media tab.
    @Published var cameraError: String?
    @Published var microphoneError: String?
    @Published var microphoneState = String(localized: "Off")
    @Published var microphoneLevel = 0.0
    @Published var microphoneDriver = MicrophoneDriver.currentStatus()
    @Published var installingMicrophoneDriver = false
    @Published var microphoneDriverError: String?
    let cameraPlayback = RemoteCameraPlayback()
    let audioPlayback = RemoteAudioPlayback()
    private var cameraWanted = false
    private var audioWanted = false
    private var mediaHost: String?
    private var mediaPort: UInt16 = 0
    /// This Mac is sending its own camera/microphone to the device that opened the session.
    @Published var sendingCamera = false
    @Published var sendingMicrophone = false
    @Published var sendingTo: UUID?
    /// Why this Mac's own camera or microphone did not start, shown under its row on its Media tab.
    @Published var cameraSendingError: String?
    @Published var microphoneSendingError: String?
    private var localCameraCapture: LocalCameraCapture?
    private var localMicrophoneCapture: LocalMicrophoneCapture?
    private var expectVideo = false
    private var expectAudio = false
    private var pendingVideo: (UInt16, UInt16, UInt16)?
    private var pendingAudio = false

    /// The name of the device this Mac sends its camera or microphone to.
    var sendingPeerName: String {
        if let sendingTo, let device = devices.first(where: { $0.deviceId == sendingTo }) {
            return device.deviceName
        }
        return String(localized: "the other device")
    }
    @Published var launchAtLogin = true
    @Published var launchAtLoginNote: String?
    @Published var choosingFolder = false
    @Published var dropTargeted = false

    private var client: NexusClient?
    let features = FeatureHub()
    let web = WebModel()
    let webAccess = WebAccessPolicy()
    private var webScreen: WebScreenController?
    private var webRemote: WebRemoteDesktop?
    private var webSoundOn = false
    private let webInput = WebInputController()
    private var webRelayTarget: UUID?
    private var webRelaySending = false
    private lazy var webMedia: WebMediaSource = {
        let source = WebMediaSource(videoSink: CameraPlaybackSink(playback: cameraPlayback))
        source.onStateChange = { [weak self] camera, microphone in
            Task { @MainActor in self?.webMediaStateChanged(camera: camera, microphone: microphone) }
        }
        return source
    }()
    private let clipboard = ClipboardBoard()
    private let pointer = SharedPointerEngine()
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
    private var direct: DirectSession?
    var desktopBusy: () -> Bool = { false }
    private var appleDirect: AppleDirect?
    @Published private(set) var desktopPorts: [UUID: UInt16] = [:]
    private var radio: BluetoothNearby?
    private var selfId = UUID()
    private let findAlarm = FindAlarm()
    @Published var findPlaying = false
    /// Devices this Mac rang in the last 20 seconds. Their Find button shows Stop. A stop that comes back from
    /// one of them means its sound was stopped over there, so the button goes back to Find.
    @Published private(set) var findsOut: Set<UUID> = []
    private var findsOutStarted: [UUID: Date] = [:]
    /// The device that started the sound playing on this Mac now. Stop here sends the stop back to it.
    private var findRinger: UUID?
    @Published var deviceDetails: [UUID: DeviceDetails] = [:]
    /// Route and last measured latency of the device page that is open, for the connection box.
    @Published var connectionQuality: DeviceConnectionInfo?
    private var rememberedDevices: [UUID: (device: NearbyDevice, seen: Date)] = [:]
    private var statusAsked: [UUID: Date] = [:]
    private var deviceTimer: Timer?
    private var pollTimer: Timer?
    private var pasteMonitor: Any?
    private var fileNames: [UUID: String] = [:]
    private var pendingFileNames: [String] = []
    private var peerNames: [UUID: String] = [:]
    private var started = false

    init() {
        if let stored = UserDefaults.standard.string(forKey: "Nexus.saveDirectory") {
            saveDirectory = URL(fileURLWithPath: stored, isDirectory: true)
        } else {
            saveDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Downloads")
        }
        if UserDefaults.standard.object(forKey: "Nexus.clipboardEnabled") != nil {
            clipboardEnabled = UserDefaults.standard.bool(forKey: "Nexus.clipboardEnabled")
        }
        pointer.setSide(pointerSide)
        // The place travels in the presence message, so it reaches the other computer while the pointer is off too.
        features.decoratePresence = { [weak self] state, id in
            guard let self, self.pointerSideStamp > 0, self.placeReceivers().contains(id) else { return }
            state.pointerSide = self.pointerSide.rawValue
            state.pointerStamp = self.pointerSideStamp
        }
        features.onPresence = { [weak self] id, state in
            guard let self, let raw = state.pointerSide, let side = PointerSide(rawValue: raw), let stamp = state.pointerStamp,
                  self.pointerTarget == nil || self.pointerTarget == id,
                  let next = PointerPlace(side: self.pointerSide, stamp: self.pointerSideStamp).heard(side: side, stamp: stamp) else { return }
            self.adoptPlace(next)
        }
        features.onPermissions = { [weak self] in
            self?.syncPointer()
            self?.syncWebAccess()
        }
        pointer.onNeighbors = { [weak self] neighbors in
            Task { @MainActor in
                self?.pointerNeighbors = neighbors
            }
        }
        pointer.onAnnounced = { [weak self] ids in
            Task { @MainActor in
                self?.pointerAnnounced = ids
            }
        }
        pointer.onAway = { [weak self] away in
            Task { @MainActor in
                self?.pointerAway = away
            }
        }
        pointer.onAccessibility = { [weak self] needed in
            Task { @MainActor in
                self?.pointerNeedsAccessibility = needed
            }
        }
        if UserDefaults.standard.object(forKey: "Nexus.sharedPointerEnabled") != nil {
            sharedPointerEnabled = UserDefaults.standard.bool(forKey: "Nexus.sharedPointerEnabled")
        }
        if sharedPointerEnabled, UserDefaults.standard.object(forKey: "Nexus.sharedKeyboardEnabled") != nil {
            sharedKeyboardEnabled = UserDefaults.standard.bool(forKey: "Nexus.sharedKeyboardEnabled")
        }
        pointer.draggedPaths = {
            let board = NSPasteboard(name: .drag)
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            return urls.filter(\.isFileURL).map(\.path)
        }
        pointer.dragBoardCount = {
            NSPasteboard(name: .drag).changeCount
        }
        pointer.onFiles = { [weak self] id, paths in
            Task { @MainActor in
                guard let self, let device = self.devices.first(where: { $0.deviceId == id }), device.platform != .ios, device.platform != .android else { return }
                self.sendDrag(paths: paths, to: id)
            }
        }
        pointer.onSaveDropped = { [weak self] paths in
            Task { @MainActor in
                self?.keepDropped(paths)
            }
        }
        audioPlayback.onLevel = { [weak self] level in
            Task { @MainActor in
                self?.microphoneLevel = level
            }
        }
        prepareLaunchAtLogin()
        clipboard.onLocalCopy = { [weak self] payload in
            Task { @MainActor in
                switch payload {
                case .text(let text):
                    self?.sendClipboard(text, announce: false)
                case .image(let data):
                    self?.sendClipboardImage(data, announce: false)
                }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: "Nexus.launchAtLogin")
        applyLaunchAtLogin(enabled)
    }

    private func prepareLaunchAtLogin() {
        let defaults = UserDefaults.standard
        let want = defaults.object(forKey: "Nexus.launchAtLogin") as? Bool ?? true
        if defaults.object(forKey: "Nexus.launchAtLogin") == nil {
            defaults.set(true, forKey: "Nexus.launchAtLogin")
        }
        applyLaunchAtLogin(want)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            launchAtLogin = enabled
            if enabled, service.status == .requiresApproval {
                launchAtLoginNote = String(localized: "Allow Nexus in System Settings, General, Login Items.")
            } else {
                launchAtLoginNote = nil
            }
        } catch {
            launchAtLogin = enabled
            launchAtLoginNote = error.localizedDescription
        }
    }

    /// The rotating id announced instead of this Mac's device id.
    func presenceID() -> UUID? {
        client?.presenceID()
    }

    /// The trusted device behind an announced id, or the id itself.
    func resolvePresence(_ id: UUID) -> UUID {
        client?.resolvePresence(id) ?? id
    }

    func localIdentity() -> (id: UUID, name: String)? {
        guard let client, let identity = try? client.identity() else { return nil }
        return (identity.id, identity.name)
    }

    func start() {
        guard !started else { return }
        started = true
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support")
        let dataDirectory = support.appendingPathComponent("Nexus", isDirectory: true)
        self.dataDirectory = dataDirectory
        directOnly = FileManager.default.fileExists(atPath: directOnlyFlag.path)
        loadClipboardHistory()
        deviceDetails = DeviceDetailStore.read(from: deviceDetailFile)
        do {
            let client = try NexusClient(
                dataDirectory: dataDirectory,
                deviceName: Host.current().localizedName ?? "Mac",
                saveDirectory: saveDirectory,
                autoAcceptPairing: false,
                autoAcceptFiles: false,
                loopbackOnly: false
            )
            // "camera" and "microphone": this Mac can send its own camera and microphone to a trusted
            // computer, which is how the other computer's Media pages tell it apart from one that cannot.
            try client.setCapabilities((["file-transfer", "clipboard", "device-context", "battery", "find-device", "camera", "microphone"] + FeatureHub.capabilities).joined(separator: ","))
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
            AppLog.shared.onAppend = { [weak self] line in
                Task { @MainActor in
                    self?.record(line)
                }
            }
            try client.start()
            self.client = client
            bindFeatures(client, dataDirectory: dataDirectory)
            web.attach(client)
            web.autostart()
            let identity = try client.identity()
            selfId = identity.id
            features.localID = identity.id
            deviceName = identity.name
            if nameDraft.isEmpty {
                nameDraft = deviceName
            }
            let radio = BluetoothNearby()
            radio.onNearby = { [weak client] sighting in
                try? client?.noteNearbyAt(id: sighting.id, name: sighting.name, platform: sighting.platform, fingerprint: "", hosts: sighting.hosts, listenPort: sighting.listenPort, source: .bluetooth)
            }
            radio.onFind = { [weak self] packet in
                self?.receiveFind(packet)
            }
            radio.onSignal = { [weak self] id, rssi in
                self?.features.heard(id, rssi: rssi)
            }
            radio.watchSignal = features.lockWhenAway
            features.watchSignal = { [weak radio] on in radio?.watchSignal = on }
            pointer.presence = { [weak client] in client?.presenceID() }
            pointer.resolve = { [weak client] id in client?.resolvePresence(id) ?? id }
            radio.presence = { [weak client] in client?.presenceID() }
            radio.resolve = { [weak client] id in client?.resolvePresence(id) ?? id }
            let direct = DirectSession(core: client)
            radio.direct = direct.radio
            direct.radio.confirmIncoming = { [weak self] id, decision in self?.confirmDirect(id, decision) ?? decision(false) }
            direct.radio.appleApprove = { [weak self] id, decision in self?.confirmDirect(id, decision) ?? decision(false) }
            direct.radio.appleAccepted = { [weak self] id in self?.appleDirect?.allow(id); self?.refresh() }
            direct.radio.paired = { [weak self] peer in
                DispatchQueue.main.async {
                    if self?.trusting == peer {
                        self?.trusting = nil
                        self?.statusMessage = nil
                    }
                    self?.refresh()
                }
            }
            appleDirect = AppleDirect(core: client, directOnly: directOnly)
            radio.start(name: identity.name, listenPort: client.listeningPort)
            self.radio = radio
            direct.busy = { [weak self] in
                guard let self else { return true }
                return self.updateWouldInterrupt || self.desktopBusy() || self.pointerAway ||
                    self.sharedPointerEnabled && !self.pointerNeighbors.isEmpty ||
                    self.features.streaming.playing != nil || self.features.streaming.hearing != nil ||
                    !self.pendingFileNames.isEmpty || self.incomingOffer != nil ||
                    self.transfers.values.contains { !$0.phase.isTerminal }
            }
            direct.status = { [weak self] message in self?.statusMessage = message }
            self.direct = direct
            refresh()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.refresh()
                    if self?.features.checkAway() == true {
                        self?.record("[PRESENCE] The phone went away. This Mac locked.")
                    }
                }
            }
        } catch {
            startupError = (error as? NexusError)?.userMessage ?? String(localized: "Nexus could not start.")
        }
    }

    var findPeers: [FindPeer] {
        devices.filter { $0.trust == .trusted && $0.online && $0.deviceId != selfId }.map {
            FindPeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, isIPad: isIPad($0))
        }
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
    /// the other is dropped as a repeat. A locked iPhone still hears Bluetooth only.
    private func ringEverywhere(_ id: UUID, _ packet: Data) {
        radio?.ring(device: id, packet: packet)
        let client = client
        Task.detached {
            try? client?.sendFind(packet, to: id)
        }
    }

    func stopLocalFind() {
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
        // A stop from a device this Mac is ringing: its sound was stopped over there.
        if !play, findsOut.contains(sender) {
            findsOut.remove(sender)
            findsOutStarted[sender] = nil
            return
        }
        if play {
            findRinger = sender
            findAlarm.play()
            findPlaying = true
        } else {
            findRinger = nil
            findAlarm.stop()
            findPlaying = false
        }
    }

    var trustedPhones: [NearbyDevice] {
        reachableMedia([.ios, .android])
    }

    var cameraPhones: [CameraPhone] {
        trustedPhones.map { CameraPhone(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, isIPad: isIPad($0)) }
    }

    var audioPhones: [AudioPhone] {
        reachableMedia([.ios, .android]).map { AudioPhone(id: $0.deviceId, name: $0.deviceName, platform: $0.platform, isIPad: isIPad($0)) }
    }

    /// An iPad announces `phone-client`; a saved system "iPadOS" also keeps its mark when it is live without it.
    func isIPad(_ device: NearbyDevice) -> Bool {
        device.platform == .ios && (device.isIPad || deviceDetails[device.deviceId]?.isIPad == true)
    }

    /// A confirmed record may be offline: its live capabilities or saved details tell an iPad from an iPhone.
    func isIPad(_ record: TrustedDeviceRecord) -> Bool {
        record.platform == .ios && (devices.first { $0.deviceId == record.deviceId }?.isIPad == true || deviceDetails[record.deviceId]?.isIPad == true)
    }

    var canStartCamera: Bool {
        cameraTarget != nil && cameraConnection != String(localized: "Connecting") && cameraConnection != String(localized: "Connected")
    }

    var canStopCamera: Bool {
        cameraConnection != String(localized: "Not connected")
    }

    var canStartAudio: Bool {
        audioTarget != nil && audioConnection != String(localized: "Connecting") && audioConnection != String(localized: "Connected")
    }

    var canStopAudio: Bool {
        audioConnection != String(localized: "Not connected")
    }

    /// Devices whose camera or microphone this Mac can take: phones always, and computers that announced
    /// they can send their own (`camera` / `microphone` / `media-streaming`), as a Mac or a PC does.
    private var mediaTargets: [NearbyDevice] {
        devices.filter { device in
            device.trust == .trusted
                && device.online
                && device.lanService?.host?.isEmpty == false
                && (device.lanService?.port ?? 0) > 0
                && Self.isPhonePlatform(device.platform)
        } + devices.filter { device in
            device.trust == .trusted
                && !Self.isPhonePlatform(device.platform)
                && device.online
                && device.lanService?.host?.isEmpty == false
                && (device.lanService?.port ?? 0) > 0
                && (device.capabilities.contains(Capability(rawValue: "camera"))
                    || device.capabilities.contains(Capability(rawValue: "microphone"))
                    || device.capabilities.contains(Capability(rawValue: FeatureName.mediaStreaming)))
        }
    }

    private static func isPhonePlatform(_ platform: DevicePlatform) -> Bool {
        platform == .ios || platform == .android
    }

    private var cameraTarget: NearbyDevice? {
        if let cameraSelection {
            return mediaTargets.first { $0.deviceId == cameraSelection }
        }
        return mediaTargets.count == 1 ? mediaTargets[0] : nil
    }

    private var audioTarget: NearbyDevice? {
        if let audioSelection {
            return mediaTargets.first { $0.deviceId == audioSelection }
        }
        return mediaTargets.count == 1 ? mediaTargets[0] : nil
    }

    private func reachableMedia(_ platforms: Set<DevicePlatform>) -> [NearbyDevice] {
        devices.filter { device in
            device.trust == .trusted
                && platforms.contains(device.platform)
                && device.online
                && device.lanService?.host?.isEmpty == false
                && (device.lanService?.port ?? 0) > 0
        }
    }

    private func watchCameraSilence() {
        cameraSilence?.cancel()
        let attempt = mediaAttempt
        let wait = DispatchWorkItem { [weak self] in
            guard let self, self.mediaAttempt == attempt, self.cameraWanted else { return }
            if Date().timeIntervalSince(self.lastVideo) >= 0.5 {
                self.stopRemoteCamera()
            } else {
                self.watchCameraSilence()
            }
        }
        cameraSilence = wait
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: wait)
    }

    private func beginMediaWait() {
        mediaAttempt += 1
        let attempt = mediaAttempt
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.mediaAttempt == attempt else { return }
                if self.audioWanted, self.audioConnection == String(localized: "Connecting") {
                    self.microphoneError = String(localized: "The other device did not start the microphone.")
                    self.stopRemoteAudio()
                }
                if self.cameraWanted, self.cameraConnection == String(localized: "Connecting") {
                    self.cameraError = String(localized: "The other device did not start the camera.")
                    self.stopRemoteCamera()
                }
            }
        }
    }

    /// Why a camera or microphone start cannot reach its device, named as the device is.
    private func awayMessage(_ id: UUID?) -> String {
        if let id, let device = devices.first(where: { $0.deviceId == id }) {
            return Self.isPhonePlatform(device.platform)
                ? String(localized: "The phone is not on this network.")
                : String(localized: "\(device.deviceName) is not on this network.")
        }
        return String(localized: "The other device is not on this network.")
    }

    /// Keep the request tied to the device the user picked. In particular, a
    /// different phone becoming reachable must not start its microphone.
    func startRemoteMedia(from id: UUID, camera: Bool) {
        guard let device = devices.first(where: { $0.deviceId == id && $0.online && $0.trust == .trusted }) else { return }
        if camera { cameraSelection = id; cameraError = nil }
        else { audioSelection = id; microphoneError = nil }
        if device.canTryDirect {
            guard trusting == nil, pendingMedia == nil else { return }
            pendingMedia = id
            requestDirect(id, then: { [weak self] peer in
                guard let self else { return }
                let wasPending = self.pendingMedia == id
                self.pendingMedia = nil
                guard wasPending, peer == id,
                      self.area == (camera ? .remoteCamera : .remoteAudio),
                      (camera ? self.cameraSelection : self.audioSelection) == id,
                      self.mediaTargets.contains(where: { $0.deviceId == id }) else { return }
                if camera { self.startRemoteCamera() } else { self.startRemoteAudio() }
            }, failed: { [weak self] in
                if self?.pendingMedia == id { self?.pendingMedia = nil }
            })
        } else if camera {
            startRemoteCamera()
        } else {
            startRemoteAudio()
        }
    }

    func cancelMediaStart() { pendingMedia = nil }

    private func startRemoteCamera() {
        guard let phone = cameraTarget, let host = phone.lanService?.host, let port = phone.lanService?.port, port > 0 else {
            cameraError = awayMessage(cameraSelection)
            return
        }
        stopLocalMedia()
        cameraError = nil
        cameraSelection = phone.deviceId
        if audioWanted { audioSelection = phone.deviceId }
        cameraWanted = true
        mediaHost = host
        mediaPort = port
        cameraPlayback.arm()
        reconcileMedia()
    }

    func stopRemoteCamera() {
        mediaAttempt += 1
        cameraSilence?.cancel()
        cameraSilence = nil
        cameraWanted = false
        cameraPlayback.reset()
        cameraConnection = String(localized: "Not connected")
        cameraState = String(localized: "Off")
        reconcileMedia()
    }

    private func startRemoteAudio() {
        guard let phone = audioTarget, let host = phone.lanService?.host, let port = phone.lanService?.port, port > 0 else {
            microphoneError = awayMessage(audioSelection)
            return
        }
        stopLocalMedia()
        microphoneError = nil
        audioSelection = phone.deviceId
        if cameraWanted { cameraSelection = phone.deviceId }
        audioWanted = true
        mediaHost = host
        mediaPort = port
        SystemMicrophone.claim()
        reconcileMedia()
    }

    /// Copies Nexus Microphone from the app into /Library/Audio/Plug-Ins/HAL after one administrator prompt.
    func installMicrophoneDriver() {
        guard !installingMicrophoneDriver else { return }
        installingMicrophoneDriver = true
        microphoneDriverError = nil
        Task {
            let error = await Task.detached(priority: .userInitiated) { MicrophoneDriver.install() }.value
            installingMicrophoneDriver = false
            microphoneDriver = MicrophoneDriver.currentStatus()
            switch error {
            case nil:
                // The new driver's live file is empty: it lists the input only for a running Nexus.
                SystemMicrophone.claim()
            case .cancelled?:
                microphoneDriverError = String(localized: "macOS did not allow the install.")
            case .notBundled?:
                microphoneDriverError = String(localized: "This copy of Nexus has no Nexus Microphone driver.")
            case .failed?:
                microphoneDriverError = String(localized: "Nexus Microphone could not be installed.")
            }
        }
    }

    /// Settings › Uninstall Nexus: stops the camera, the microphone, a ring, and closes the core, so the device
    /// key and the data folder can go. Returns the data folder. Nexus quits or starts again afterwards.
    func stopForUninstall() -> URL {
        stopLocalMedia()
        stopRemoteCamera()
        stopRemoteAudio()
        stopLocalFind()
        stopWebIntegrations()
        features.headset.stop()
        features.stop()
        SystemMicrophone.release()
        appleDirect?.stop()
        direct?.stop()
        direct = nil
        web.attach(nil)
        client?.shutdown()
        client = nil
        return dataDirectory
    }

    /// Stops every action a browser started: the screen stream, held input, browser media, and computer sound.
    func stopWebIntegrations() {
        webScreen?.stop()
        webScreen = nil
        if let target = webRelayTarget {
            try? client?.sendFeature(#"{"feature":"camera","kind":"web-stop"}"#, to: target)
        }
        webRelayTarget = nil
        webRelaySending = false
        webRemote?.stopAll()
        webRemote = nil
        webInput.stop()
        webSoundOn = false
        features.streaming.stopWebSound()
        webMedia.stop()
        browserCameraActive = false
        browserMicrophoneActive = false
    }

    private func remoteDesktop() -> WebRemoteDesktop {
        if let webRemote { return webRemote }
        let remote = WebRemoteDesktop(
            hostID: selfId,
            endpoint: { [weak self] id in
                guard let device = self?.devices.first(where: { $0.deviceId == id }),
                      let host = device.lanService?.host, !host.isEmpty else { return nil }
                // NXRD listens on its own UDP port, not the NXS1 file port from the device's LAN service.
                return (host, 47_623)
            },
            identity: { [weak self] in try? self?.client?.devicePublicKey() },
            agree: { [weak self] id, context in try? self?.client?.udpKey(id, context: context) },
            presence: { [weak self] in self?.presenceID() },
            sendFrame: { [weak self] data, timestamp, keyframe, width, height, fps in
                try? self?.client?.webScreenFrame(data: data, timestampUs: timestamp, keyframe: keyframe, width: width, height: height, fps: fps)
            },
            reportError: { [weak self] code, message in
                try? self?.client?.webReportError(code: code, message: message)
            }
        )
        webRemote = remote
        return remote
    }

    private func handleWebMedia(_ json: String) {
        guard let data = json.data(using: .utf8),
              let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let camera = (value["camera"] as? Bool) ?? false
        let microphone = (value["microphone"] as? Bool) ?? false
        let requested = (value["device"] as? String).flatMap(UUID.init(uuidString:))
        let target = requested == selfId ? nil : requested
        if webRelayTarget != target {
            if let old = webRelayTarget {
                try? client?.sendFeature(#"{"feature":"camera","kind":"web-stop"}"#, to: old)
            }
            if webRelaySending {
                client?.stopMedia()
                webRelaySending = false
            }
            webRelayTarget = target
        }
        if let target {
            if camera || microphone {
                let payload: [String: Any] = ["feature": "camera", "kind": "web-open", "camera": camera, "microphone": microphone]
                if let body = try? JSONSerialization.data(withJSONObject: payload), let text = String(data: body, encoding: .utf8) {
                    try? client?.sendFeature(text, to: target)
                }
            } else {
                try? client?.sendFeature(#"{"feature":"camera","kind":"web-stop"}"#, to: target)
                if webRelaySending {
                    client?.stopMedia()
                    webRelaySending = false
                }
                webRelayTarget = nil
            }
        }
        webMedia.handle(json: json)
    }

    /// The browser camera/microphone goes to another computer: that computer asked this Mac for media
    /// (it opened a media session), so send the browser frames instead of capturing this Mac's own camera.
    private func startWebMediaReceive(from id: UUID, camera: Bool, microphone: Bool) {
        guard let device = devices.first(where: { $0.deviceId == id }),
              let host = device.lanService?.host, !host.isEmpty,
              let port = device.lanService?.port, port > 0 else { return }
        stopLocalMedia()
        cameraPlayback.reset()
        audioPlayback.reset()
        cameraSelection = id
        audioSelection = id
        cameraWanted = camera
        audioWanted = microphone
        mediaHost = host
        mediaPort = port
        mediaAttempt += 1
        if camera {
            cameraConnection = String(localized: "Connecting")
            cameraState = String(localized: "Off")
        }
        if microphone {
            audioConnection = String(localized: "Connecting")
            microphoneState = String(localized: "Off")
            SystemMicrophone.claim()
        }
        beginMediaWait()
        do {
            try client?.openMedia(
                host: host,
                port: port,
                video: camera,
                audio: microphone,
                maxWidth: camera ? 1920 : 0,
                maxHeight: camera ? 1080 : 0,
                maxFps: camera ? 60 : 0
            )
        } catch {
            cameraWanted = false
            audioWanted = false
            cameraConnection = String(localized: "Not connected")
            audioConnection = String(localized: "Not connected")
        }
    }

    private func stopWebMediaReceive() {
        stopRemoteCamera()
        stopRemoteAudio()
    }

    private func webMediaStateChanged(camera: Bool, microphone: Bool) {
        browserCameraActive = camera
        browserMicrophoneActive = microphone
        if !microphone && audioConnection == String(localized: "Not connected") && !sendingMicrophone {
            SystemMicrophone.release()
        }
        if !camera && !cameraWanted {
            cameraPlayback.reset()
        }
    }

    /// Stops a browser's camera/microphone source from the Media page.
    func stopBrowserMedia() {
        web.stopBrowserMedia()
    }

    func stopRemoteAudio() {
        mediaAttempt += 1
        audioWanted = false
        audioPlayback.reset()
        audioConnection = String(localized: "Not connected")
        microphoneState = String(localized: "Off")
        microphoneLevel = 0
        reconcileMedia()
    }

    private func reconcileMedia() {
        guard let client else { return }
        guard cameraWanted || audioWanted, let host = mediaHost, mediaPort > 0 else {
            mediaHost = nil
            client.stopMedia()
            return
        }
        var waiting = false
        if cameraWanted, cameraConnection == String(localized: "Not connected") {
            cameraConnection = String(localized: "Connecting")
            cameraState = String(localized: "Off")
            waiting = true
        }
        if audioWanted, audioConnection == String(localized: "Not connected") {
            audioConnection = String(localized: "Connecting")
            microphoneState = String(localized: "Off")
            waiting = true
        }
        if waiting { beginMediaWait() }
        do {
            try client.openMedia(
                host: host,
                port: mediaPort,
                video: cameraWanted,
                audio: audioWanted,
                maxWidth: cameraWanted ? 1920 : 0,
                maxHeight: cameraWanted ? 1080 : 0,
                maxFps: cameraWanted ? 60 : 0
            )
        } catch {
            let message = (error as? NexusError)?.userMessage ?? String(localized: "The other device's media could not start.")
            if cameraConnection == String(localized: "Connecting") {
                cameraWanted = false
                cameraConnection = String(localized: "Not connected")
                cameraError = message
            }
            if audioConnection == String(localized: "Connecting") {
                audioWanted = false
                audioConnection = String(localized: "Not connected")
                microphoneError = message
            }
        }
    }

    func applyMedia(_ event: NexusMediaEvent) {
        switch event {
        case .ready(let width, let height, let fps, let sampleRate, let channels):
            if cameraWanted, width > 0, height > 0 {
                let wasConnected = cameraConnection == String(localized: "Connected")
                cameraConnection = String(localized: "Connected")
                cameraState = String(localized: "On · \(Int(width))×\(Int(height)) · \(Int(fps)) fps")
                cameraError = nil
                if !wasConnected {
                    lastVideo = Date()
                    cameraPlayback.arm()
                    watchCameraSilence()
                }
            } else if cameraWanted {
                cameraWanted = false
                cameraPlayback.reset()
                cameraConnection = String(localized: "Not connected")
                cameraState = String(localized: "Off")
            }
            if audioWanted, sampleRate > 0, channels > 0 {
                let wasConnected = audioConnection == String(localized: "Connected")
                audioConnection = String(localized: "Connected")
                microphoneState = String(localized: "On · \(Int(sampleRate)) Hz")
                microphoneError = nil
                if !wasConnected { SystemMicrophone.claim() }
            } else if audioWanted {
                audioWanted = false
                audioPlayback.reset()
                audioConnection = String(localized: "Not connected")
                microphoneState = String(localized: "Off")
                microphoneLevel = 0
            }
            if cameraConnection != String(localized: "Connecting"), audioConnection != String(localized: "Connecting") {
                mediaAttempt += 1
            }
        case .video(let timestampUs, let keyframe, let bytes):
            if webRelayTarget != nil {
                // The browser's camera goes to another computer: this Mac does not also become Nexus Camera.
                if webRelaySending {
                    try? client?.sendMedia(video: true, flags: keyframe ? 1 : 0, timestampUs: timestampUs, bytes: bytes)
                }
                return
            }
            if webMedia.camera {
                webMedia.video(bytes, timestampUs: timestampUs, keyframe: keyframe)
                return
            }
            guard cameraWanted, !sendingCamera else { return }
            lastVideo = Date()
            cameraPlayback.decode(bytes: bytes, timestampUs: timestampUs, keyframe: keyframe)
        case .audio(let timestampUs, let bytes):
            if webRelayTarget != nil {
                // The browser's microphone goes to another computer: this Mac does not also become Nexus Microphone.
                if webRelaySending {
                    try? client?.sendMedia(video: false, flags: 0, timestampUs: timestampUs, bytes: bytes)
                }
                return
            }
            if webMedia.microphone {
                webMedia.audio(bytes)
                return
            }
            guard audioWanted, !sendingMicrophone else { return }
            audioPlayback.push(bytes)
        case .stopped(let reason):
            mediaAttempt += 1
            cameraSilence?.cancel()
            cameraSilence = nil
            cameraWanted = false
            audioWanted = false
            mediaHost = nil
            webRelaySending = false
            stopLocalMedia()
            cameraPlayback.reset()
            audioPlayback.reset()
            cameraConnection = String(localized: "Not connected")
            audioConnection = String(localized: "Not connected")
            cameraState = String(localized: "Off")
            microphoneState = String(localized: "Off")
            microphoneLevel = 0
            let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text != "stop" {
                // The phone says why in English; the table has its words.
                statusMessage = String(localized: String.LocalizationValue(text))
            }
        case .opened(let device, let video, let audio, let maxWidth, let maxHeight, let maxFps):
            if let device, webRelayTarget == device, webMedia.camera || webMedia.microphone {
                stopLocalMedia()
                webRelaySending = true
                try? client?.mediaReady(
                    width: webMedia.camera ? 1920 : 0,
                    height: webMedia.camera ? 1080 : 0,
                    fps: webMedia.camera ? 30 : 0,
                    sampleRate: webMedia.microphone ? 48_000 : 0,
                    channels: webMedia.microphone ? 1 : 0
                )
            } else {
                beginLocalMedia(device: device, video: video, audio: audio, maxWidth: Int(maxWidth), maxHeight: Int(maxHeight), maxFps: Int(maxFps))
            }
        case .keyframeWanted:
            localCameraCapture?.requestKeyframe()
        case .streamStopped(let reason):
            if features.streaming.hearing != nil {
                features.streaming.phoneStopped(reason)
            } else {
                features.streaming.ended(reason)
            }
        case .streamOpened(let device, let sampleRate, let channels):
            // A phone's screen broadcast or another computer's sound opens a stream to this Mac.
            let from = device.flatMap { id in devices.first { $0.deviceId == id }?.deviceName }
                ?? features.peers(FeatureName.mediaStreaming, phonesOnly: false).first?.name
                ?? String(localized: "the other device")
            features.streaming.phoneOpened(sampleRate: sampleRate, channels: channels, from: from)
        case .streamAudio(_, let bytes):
            features.streaming.phoneSamples(bytes)
        }
    }

    /// Another trusted device opened a camera/microphone session to this Mac: take this Mac's own camera
    /// and microphone, as a phone does, and tell the asker their size once both sides are ready.
    private func beginLocalMedia(device: UUID?, video: Bool, audio: Bool, maxWidth: Int, maxHeight: Int, maxFps: Int) {
        stopLocalMedia()
        sendingTo = device
        expectVideo = video
        expectAudio = audio
        pendingVideo = nil
        pendingAudio = false
        cameraSendingError = nil
        microphoneSendingError = nil
        let client = client
        if video {
            let capture = LocalCameraCapture()
            localCameraCapture = capture
            sendingCamera = true
            capture.start(
                maxWidth: maxWidth > 0 ? maxWidth : 1920,
                maxHeight: maxHeight > 0 ? maxHeight : 1080,
                maxFps: maxFps > 0 ? maxFps : 60,
                send: { [weak self, weak capture] flags, timestamp, bytes in
                    guard let self, let capture, self.localCameraCapture === capture else { return }
                    try? client?.sendMedia(video: true, flags: flags, timestampUs: timestamp, bytes: bytes)
                },
                ready: { [weak self, weak capture] width, height, fps in
                    guard let self, let capture, self.localCameraCapture === capture else { return }
                    self.pendingVideo = (width, height, fps)
                    self.publishLocalReady()
                },
                failed: { [weak self, weak capture] message in
                    Task { @MainActor in
                        guard let self, let capture, self.localCameraCapture === capture else { return }
                        self.localCaptureFailed(camera: true, message: message)
                    }
                }
            )
        }
        if audio {
            let capture = LocalMicrophoneCapture()
            localMicrophoneCapture = capture
            sendingMicrophone = true
            capture.start(
                send: { [weak self, weak capture] timestamp, bytes in
                    guard let self, let capture, self.localMicrophoneCapture === capture else { return }
                    try? self.client?.sendMedia(video: false, flags: 0, timestampUs: timestamp, bytes: bytes)
                },
                ready: { [weak self, weak capture] in
                    guard let self, let capture, self.localMicrophoneCapture === capture else { return }
                    self.pendingAudio = true
                    self.publishLocalReady()
                },
                failed: { [weak self, weak capture] message in
                    Task { @MainActor in
                        guard let self, let capture, self.localMicrophoneCapture === capture else { return }
                        self.localCaptureFailed(camera: false, message: message)
                    }
                }
            )
        }
    }

    private func publishLocalReady() {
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
        localCameraCapture?.requestKeyframe()
    }

    private func localCaptureFailed(camera: Bool, message: String) {
        stopSendingLocalMedia(camera: camera)
        if camera {
            cameraSendingError = message
        } else {
            microphoneSendingError = message
        }
    }

    /// Stops one local capture, updating the format of the session if the other remains.
    func stopSendingLocalMedia(camera: Bool) {
        if camera {
            let capture = localCameraCapture
            localCameraCapture = nil
            capture?.stop()
            sendingCamera = false
            expectVideo = false
            pendingVideo = nil
            cameraSendingError = nil
        } else {
            let capture = localMicrophoneCapture
            localMicrophoneCapture = nil
            capture?.stop()
            sendingMicrophone = false
            expectAudio = false
            pendingAudio = false
            microphoneSendingError = nil
        }
        if expectVideo || expectAudio {
            publishLocalReady()
        } else {
            sendingTo = nil
            client?.stopMedia()
        }
    }

    private func stopLocalMedia() {
        let camera = localCameraCapture
        let microphone = localMicrophoneCapture
        localCameraCapture = nil
        localMicrophoneCapture = nil
        camera?.stop()
        microphone?.stop()
        sendingCamera = false
        sendingMicrophone = false
        sendingTo = nil
        expectVideo = false
        expectAudio = false
        pendingVideo = nil
        pendingAudio = false
    }

    private func syncWebAccess() {
        webAccess.update(clipboardEnabled: clipboardEnabled, permissions: features.permissions)
    }

    private func startBrowserSound() {
        guard let client else { return }
        webSoundOn = true
        features.streaming.startWebSound(send: { [weak client] time, data in
            try? client?.webSoundAudio(timestampUs: time, data: data)
        }, failed: { [weak self, weak client] message in
            Task { @MainActor in
                self?.webSoundOn = false
                try? client?.webReportError(code: "sound_recording", message: message)
                self?.statusMessage = message
            }
        })
    }

    private func bindFeatures(_ client: NexusClient, dataDirectory: URL) {
        syncWebAccess()
        webScreen?.stop()
        let screen = WebScreenController(
            sendFrame: { [weak client] data, timestamp, keyframe, width, height, fps in
                try? client?.webScreenFrame(data: data, timestampUs: timestamp, keyframe: keyframe, width: width, height: height, fps: fps)
            },
            reportError: { [weak client] code, message in
                try? client?.webReportError(code: code, message: message)
            }
        )
        webScreen = screen
        webInput.onError = { [weak client] code, message in
            try? client?.webReportError(code: code, message: message)
        }
        client.webSetPolicy { [webAccess] kind, id in
            kind == 1 ? webAccess.allowsClipboard(id) : true
        }
        features.devices = { [weak self] in self?.devices ?? [] }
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
        features.openStream = { [weak self, weak client] device in
            guard let client, let host = device.lanService?.host, let port = device.lanService?.port else {
                self?.features.streaming.status = self?.awayMessage(device.deviceId)
                return false
            }
            do {
                try client.openStream(host: host, port: port, sampleRate: SystemSoundCapture.sampleRate, channels: SystemSoundCapture.channels)
                return true
            } catch {
                self?.features.streaming.status = (error as? NexusError)?.userMessage ?? String(localized: "The stream could not start.")
                return false
            }
        }
        features.streamSamples = { [weak client] time, data in
            try? client?.sendStream(timestampUs: time, bytes: data)
        }
        features.closeStream = { [weak client] in client?.stopStream() }
        features.start(dataDirectory: dataDirectory)
        features.webMediaOpen = { [weak self] id, camera, microphone in
            Task { @MainActor in self?.startWebMediaReceive(from: id, camera: camera, microphone: microphone) }
        }
        features.webMediaStop = { [weak self] id in
            Task { @MainActor in
                guard let self, self.cameraSelection == id || self.audioSelection == id else { return }
                if self.cameraWanted || self.audioWanted { self.stopWebMediaReceive() }
            }
        }
        features.onRemoteState = { [weak self] json in
            guard let self, let client = self.client else { return }
            try? client.sendFeature(json, to: self.selfId)
        }
        FeatureLinks.handler = { [weak self] url in
            guard let self else { return false }
            let handled = self.features.open(url)
            if handled {
                self.selectArea(.callsMessages)
                MainWindow.show()
            }
            return handled
        }
    }

    func selectArea(_ area: AppArea, fromDevice id: UUID? = nil) {
        guard pageVisibility.shows(area) else { return }
        if let id {
            sectionTargets[AppSection.of(area).rawValue] = id
            switch area {
            case .fileTransfer: selectedID = id
            case .remoteCamera: cameraSelection = id
            case .remoteAudio: audioSelection = id
            case .mediaStreaming: if features.streaming.playing == nil { features.streaming.phone = id }
            case .sharedPointer: selectPointer(id)
            default: break
            }
        }
        plannedFeature = nil
        deviceDetail = nil
        self.area = area
        syncClipboardWatch()
        watchDeviceDetails()
    }

    /// Opens one device on the Devices page.
    func openDevice(_ id: UUID) {
        selectArea(.devices)
        deviceDetail = id
    }

    private func confirmDirect(_ id: UUID, _ decision: @escaping (Bool) -> Void) {
        guard let name = devices.first(where: { $0.deviceId == id && $0.trust == .trusted })?.deviceName else {
            decision(false); return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Nexus Direct")
        alert.informativeText = String(localized: "Allow \(name) to connect through Nexus Direct?")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Connect"))
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window) { response in decision(response == .alertSecondButtonReturn) }
        } else { decision(alert.runModal() == .alertSecondButtonReturn) }
    }

    func connectDirect(_ id: UUID) {
        guard devices.contains(where: { $0.deviceId == id && $0.trust == .trusted && $0.canTryDirect }) else { return }
        requestDirect(id)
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
        guard area == .devices else { return }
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

    func selectPlanned(_ feature: PlannedFeature) {
        plannedFeature = feature
        syncClipboardWatch()
    }

    func syncClipboardWatch() {
        let hasTrustedPeer = trusted.contains { $0.state == .trusted && $0.deviceId != selfId }
            || devices.contains { $0.trust == .trusted && $0.deviceId != selfId }
        clipboard.setWatching(clipboardEnabled && hasTrustedPeer)
    }

    /// Clipboard travels on the file connection, so a trusted device that is only nearby has nowhere to send.
    private func clipboardTargets() -> [NearbyDevice] {
        devices.filter { device in
            device.trust == .trusted
                && features.permissions.allows(.clipboard, device.deviceId)
                && (device.platform != .web || device.capabilities.contains(.clipboard))
                && device.online
                && device.transports.contains(.localNetwork)
                && device.lanService?.host?.isEmpty == false
                && (device.lanService?.port ?? 0) != 0
        }
    }

    private func clipboardUnavailable() -> String {
        if devices.contains(where: { $0.trust == .trusted }) {
            return "No trusted computer is on this network."
        }
        return String(localized: "Add a device on the Devices page first.")
    }

    func sendClipboard(_ text: String, announce: Bool = true, remember: Bool = true) {
        guard clipboardEnabled else { return }
        guard !text.isEmpty, text.utf8.count <= 200 * 1024 * 1024 else {
            statusMessage = String(localized: "That text is too long to sync.")
            return
        }
        if remember { rememberClipboardText(text) }
        let targets = clipboardTargets()
        guard !targets.isEmpty else {
            if announce { statusMessage = clipboardUnavailable() }
            return
        }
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
                        let retry: Bool
                        switch error {
                        case .invalidArgument(let message), .io(let message):
                            retry = message.contains("not connected") || message.contains("session closed")
                        default:
                            retry = false
                        }
                        guard retry else { throw error }
                        let peer = try client.connectDevice(deviceId)
                        try client.sendClipboard(text, to: peer)
                    }
                } catch {
                    let message = (error as? NexusError)?.userMessage ?? String(localized: "The clipboard could not be sent.")
                    // Clipboard sync runs on its own: a phone that just closed Nexus is not an error to show.
                    if (error as? NexusError)?.isUnreachable == true {
                        await MainActor.run { self.record("[CLIPBOARD] \(device.deviceName): \(message)") }
                        return
                    }
                    await MainActor.run { self.statusMessage = message }
                }
            }
        }
    }

    func sendClipboardImage(_ data: Data, announce: Bool = true, remember: Bool = true) {
        guard clipboardEnabled else { return }
        guard !data.isEmpty, data.count <= 200 * 1024 * 1024 else {
            statusMessage = String(localized: "That photo is too large to sync.")
            return
        }
        if remember { rememberClipboardImage(data) }
        let targets = clipboardTargets()
        guard !targets.isEmpty else {
            if announce { statusMessage = clipboardUnavailable() }
            return
        }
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
                        let retry: Bool
                        switch error {
                        case .invalidArgument(let message), .io(let message):
                            retry = message.contains("not connected") || message.contains("session closed")
                        default:
                            retry = false
                        }
                        guard retry else { throw error }
                        let peer = try client.connectDevice(deviceId)
                        try client.sendClipboardImage(bytes, to: peer)
                    }
                } catch {
                    let message = (error as? NexusError)?.userMessage ?? String(localized: "The photo could not be sent.")
                    if (error as? NexusError)?.isUnreachable == true {
                        await MainActor.run { self.record("[CLIPBOARD] \(device.deviceName): \(message)") }
                        return
                    }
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
            clipboard.receiveImage(image)
            clipboardPreview = image
            clipboardText = ""
            sendClipboardImage(image, remember: false)
        } else if let text = item.text, !text.isEmpty {
            clipboard.receive(text)
            clipboardText = text
            clipboardPreview = nil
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

    private func rememberClipboardText(_ text: String, from peer: UUID? = nil) {
        let source = clipboardSource(peer)
        if clipboardHistory.first?.image == nil, clipboardHistory.first?.text == text, clipboardHistory.first?.source == source {
            clipboardText = text
            clipboardPreview = nil
            return
        }
        var next = clipboardHistory
        next.insert(ClipboardHistoryItem(id: UUID(), text: text, image: nil, thumbnail: nil, source: source, time: Date()), at: 0)
        clipboardHistory = Self.trimmed(next)
        clipboardText = text
        clipboardPreview = nil
        saveClipboardHistory()
    }

    private func rememberClipboardImage(_ data: Data, from peer: UUID? = nil) {
        let source = clipboardSource(peer)
        if let latest = clipboardHistory.first?.image, latest == data, clipboardHistory.first?.source == source {
            clipboardPreview = data
            clipboardText = ""
            return
        }
        var next = clipboardHistory
        next.insert(ClipboardHistoryItem(id: UUID(), text: nil, image: data, thumbnail: ClipboardCopy.thumbnail(data), source: source, time: Date()), at: 0)
        clipboardHistory = Self.trimmed(next)
        clipboardPreview = data
        clipboardText = ""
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
                items.append(ClipboardHistoryItem(id: UUID(), text: nil, image: png, thumbnail: ClipboardCopy.thumbnail(png), source: record.source, time: record.time))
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

    /// ⌘V on the File transfer page sends the files copied in Finder.
    /// The monitor stays installed once the page has been shown and checks the page on each key press:
    /// removing it on `onDisappear` raced the next page's `onAppear` and left ⌘V dead.
    /// The V key is matched by its key code, so ⌘V works in the Russian layout too ("м").
    func watchFilePaste(_ on: Bool) {
        guard on, pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags == .command, event.keyCode == 9 else { return event }
            guard let self, self.area == .fileTransfer else { return event }
            guard let window = event.window ?? NSApp.keyWindow, window.identifier?.rawValue != "send",
                  !(window.firstResponder is NSText) else { return event }
            self.pasteCopiedFiles()
            return nil
        }
    }

    func pasteCopiedFiles() {
        let board = NSPasteboard.general
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else {
            statusMessage = String(localized: "Copy a file first, then paste.")
            return
        }
        send(urls: files)
    }

    /// Opens the file chooser for the selected device. An NSOpenPanel and not a second
    /// `.fileImporter`: two importers on one view leave only the last one working.
    func chooseFilesToSend() {
        guard let id = selectedID else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Send")
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.send(urls: panel.urls, to: id)
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }

    func send(urls: [URL]) {
        guard let selectedID else { return }
        send(urls: urls, to: selectedID)
    }

    func send(urls: [URL], to id: UUID) {
        guard !urls.isEmpty else { return }
        guard let device = devices.first(where: { $0.deviceId == id }) else { return }
        guard device.canSendFiles else { return }
        if device.canTryDirect {
            requestDirect(id) { [weak self] peer in self?.send(urls: urls, to: peer) }
            return
        }
        statusMessage = nil
        TransferChime.sending()
        let deviceId = device.deviceId
        let deviceName = device.deviceName
        for url in urls {
            let client = client
            let name = url.lastPathComponent
            Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let client else { return }
                await MainActor.run {
                    self.pendingFileNames.append(name)
                    self.peerNames[deviceId] = deviceName
                }
                do {
                    let peer = try client.connectDevice(deviceId)
                    _ = try client.sendFile(path: url.path, to: peer)
                    await MainActor.run {
                        self.forgetPendingFile(name)
                        self.refresh()
                    }
                } catch {
                    await MainActor.run { self.forgetPendingFile(name) }
                    let message = (error as? NexusError)?.userMessage ?? String(localized: "The file could not be sent.")
                    if message == "cancelled" { return }
                    await MainActor.run { self.statusMessage = message }
                }
            }
        }
    }

    /// Sends files dragged across the screen edge. The other computer drops them where the button comes up.
    func sendDrag(paths: [String], to id: UUID) {
        guard !paths.isEmpty, let device = devices.first(where: { $0.deviceId == id }), device.canSendFiles else { return }
        statusMessage = nil
        let deviceName = device.deviceName
        let client = client
        let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        Task.detached {
            guard let client else { return }
            await MainActor.run {
                self.pendingFileNames.append(contentsOf: names)
                self.peerNames[id] = deviceName
            }
            do {
                let peer = try client.connectDevice(id)
                try client.sendDrag(paths: paths, drag: UUID(), to: peer)
                await MainActor.run {
                    self.forgetPendingFiles(names)
                    self.refresh()
                }
            } catch {
                await MainActor.run { self.forgetPendingFiles(names) }
                let message = (error as? NexusError)?.userMessage ?? String(localized: "The files could not be sent.")
                if message == "cancelled" { return }
                await MainActor.run { self.statusMessage = message }
            }
        }
    }

    /// A send that ended, failed or was cancelled must not leave the pending name behind:
    /// `busy` treats a non-empty queue as a transfer in progress and blocks Nexus Direct.
    private func forgetPendingFile(_ name: String) {
        forgetPendingFiles([name])
    }

    private func forgetPendingFiles(_ names: [String]) {
        for name in names {
            if let index = pendingFileNames.firstIndex(of: name) {
                pendingFileNames.remove(at: index)
            }
        }
    }

    /// The button came up on this Mac before dragged files arrived. Keep them in the save folder.
    func keepDropped(_ paths: [String]) {
        let manager = FileManager.default
        try? manager.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        var kept = 0
        for path in paths {
            let source = URL(fileURLWithPath: path)
            var target = saveDirectory.appendingPathComponent(source.lastPathComponent)
            var copy = 2
            while manager.fileExists(atPath: target.path) {
                let base = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                target = saveDirectory.appendingPathComponent(ext.isEmpty ? "\(base) \(copy)" : "\(base) \(copy).\(ext)")
                copy += 1
            }
            if (try? manager.moveItem(at: source, to: target)) != nil {
                kept += 1
            }
        }
        if kept > 0 {
            statusMessage = "Saved to \(saveDirectory.lastPathComponent): the button came up before the copy finished."
            record("[TRANSFER] kept \(kept) dragged item(s) in \(saveDirectory.path)")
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

    func requestDirect(_ id: UUID, then action: ((UUID) -> Void)? = nil, failed: (() -> Void)? = nil) {
        guard trusting == nil, let direct, let client, let radio,
              let device = devices.first(where: { $0.deviceId == id }) else {
            failed?()
            return
        }
        let plan = client.directPlan(id)
        if plan == .lan || plan == .connected {
            refresh()
            let live = devices.first(where: { $0.deviceId == id })
            let ready = plan == .connected
                ? live?.online == true && live?.transports.contains(.direct) == true
                : live?.lanService != nil
            guard ready else {
                statusMessage = String(localized: "The device is no longer available for Nexus Direct.")
                failed?()
                return
            }
            if let action { action(id) }
            else if device.trust == .unknown { trustDevice(id) }
            else { selectedID = id }
            return
        }
        guard [.apple, .join, .joinWindows].contains(plan) else {
            statusMessage = String(localized: "The device is no longer available for Nexus Direct.")
            failed?()
            return
        }
        trusting = id
        statusMessage = String(localized: "Waiting for the other device to allow this connection.")
        if plan == .apple {
            radio.requestDirect(DirectRequest(core: client, peer: id, apple: true), windows: false) { [weak self] ok in
                guard let self else { return }
                if ok {
                    self.appleDirect?.allow(id)
                    self.waitForAppleDirect(id, deadline: Date().addingTimeInterval(25), then: action)
                } else {
                    self.trusting = nil
                    self.statusMessage = String(localized: "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")
                    failed?()
                }
            }
            return
        }
        direct.request(id) { [weak self] peer in
            guard let self else { return }
            self.trusting = nil
            self.refresh()
            if let peer, self.client?.directActive(peer) == true {
                self.statusMessage = nil
                self.selectedID = peer
                action?(peer)
            } else {
                self.statusMessage = String(localized: "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")
                failed?()
            }
        }
        if device.trust == .trusted {
            radio.requestDirect(DirectRequest(core: client, peer: id, apple: false), windows: plan == .joinWindows) { [weak direct] ok in
                if !ok { direct?.requestFailed(id) }
            }
        }
    }

    private func waitForAppleDirect(_ id: UUID, deadline: Date, then action: ((UUID) -> Void)?) {
        guard trusting == id else { return }
        refresh()
        if devices.first(where: { $0.deviceId == id })?.lanService != nil {
            trusting = nil
            statusMessage = nil
            selectedID = id
            action?(id)
        } else if Date() >= deadline {
            trusting = nil
            statusMessage = String(localized: "The peer-to-peer Wi-Fi connection timed out. Keep Nexus open on both devices.")
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.waitForAppleDirect(id, deadline: deadline, then: action)
            }
        }
    }

    func trustDevice(_ id: UUID) {
        if devices.contains(where: { $0.deviceId == id && $0.canTryDirect }) {
            requestDirect(id)
            return
        }
        guard trusting == nil else { return }
        let device = devices.first(where: { $0.deviceId == id })
        let bleOnly = device?.trust == .unknown && device?.online == true &&
            device?.transports.contains(.bluetooth) == true && device?.lanService == nil
        if bleOnly, let client, let radio {
            trusting = id
            statusMessage = String(localized: "Waiting for the other device to allow this connection.")
            radio.requestPair(id, core: client) { [weak self] ok, _ in
                guard let self else { return }
                self.trusting = nil
                if ok {
                    self.statusMessage = nil
                    self.refresh()
                } else {
                    self.statusMessage = String(localized: "The device could not be confirmed.")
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
                }
            }
        }
    }

    func allowPairing() {
        guard let id = pairingPrompt?.deviceId else { return }
        let name = pairingPrompt?.deviceName ?? "this device"
        DeviceApproval.confirm(reason: String(localized: "Allow \(name) to pair with this Mac.")) { [weak self] ok, message in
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
            try? self.client?.decidePairing(device: id, accept: true)
        }
    }

    /// Stops waiting on this screen. The other device still decides; its answer arrives later or times out.
    func dismissPairingCode() {
        pairingCode = nil
    }

    func rejectPairing() {
        guard let id = pairingPrompt?.deviceId else { return }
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
        try? client?.setSaveDirectory(saveDirectory)
        incomingOffer = nil
        try? client?.decideTransfer(id: id, accept: true)
    }

    func declineIncoming() {
        guard let id = incomingOffer?.transferId else { return }
        incomingOffer = nil
        try? client?.decideTransfer(id: id, accept: false)
    }

    func chooseSaveDirectory(_ url: URL) {
        saveDirectory = url
        UserDefaults.standard.set(url.path, forKey: "Nexus.saveDirectory")
        try? client?.setSaveDirectory(url)
    }

    func removeTrusted(_ id: UUID) {
        try? client?.removeTrust(id)
        features.forget(id)
        refresh()
    }

    func blockTrusted(_ id: UUID) {
        try? client?.block(id)
        features.forget(id)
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
        } catch {
            statusMessage = (error as? NexusError)?.userMessage ?? String(localized: "The name could not be saved.")
        }
    }

    func setVerbose(_ enabled: Bool) {
        verboseLogs = enabled
        AppLog.shared.isVerbose = enabled
    }

    var selectedDevice: NearbyDevice? {
        devices.first { $0.deviceId == selectedID }
    }

    var visibleTransfers: [TransferSnapshot] {
        let values = Array(transfers.values)
        return values.filter { !$0.phase.isTerminal } + values.filter(\.phase.isTerminal).suffix(4)
    }

    func refresh() {
        guard let client else { return }
        web.refresh()
        direct?.poll()
        // The poll runs every second. Publishing a list that did not change redraws the open page each time,
        // and on the Clipboard page every such redraw leaves a tracking record behind in SwiftUI.
        if let found = try? client.devices() {
            if trusting == nil, let radio, direct?.radio.canPair?() == true,
               found.contains(where: { $0.bluetooth && $0.trust == .unknown }),
               let seen = client.presenceRefreshCandidate() {
                radio.requestPair(seen, core: client, refresh: true) { [weak self] ok, _ in
                    if ok { self?.refresh() }
                }
            }
            appleDirect?.update(found)
            let ports = Dictionary(uniqueKeysWithValues: found.compactMap { device in
                appleDirect?.desktopPort(device.id).map { (device.id, $0) }
            })
            if ports != desktopPorts { desktopPorts = ports }
            let next = retainDevices(found.map(nearbyDevice))
            if !Self.sameDevices(devices, next) {
                devices = next
            }
            for device in found {
                peerNames[device.id] = device.name
            }
        }
        if let records = try? client.trusted() {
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
            if next != trusted {
                trusted = next
            }
        }
        syncClipboardWatch()
        syncPointer()
        requestFreshDeviceDetails()
        features.refreshPhones()
        refreshConnectionQuality()
    }

    private func refreshConnectionQuality() {
        guard let id = deviceDetail, let quality = client?.quality(id) else {
            if connectionQuality != nil { connectionQuality = nil }
            return
        }
        let next = Self.connectionInfo(quality)
        if next != connectionQuality { connectionQuality = next }
    }

    private static func connectionInfo(_ quality: NexusConnectionQuality) -> DeviceConnectionInfo {
        DeviceConnectionInfo(
            route: quality.route.rawValue,
            direct: quality.direct,
            rttMs: quality.rttMs,
            resumes: quality.resumes
        )
    }

    /// Connects if needed, pings the device and records its round-trip. Runs off the UI thread.
    func measureConnection(_ id: UUID) async -> DeviceConnectionInfo? {
        guard let client else { return nil }
        let quality = await Task.detached { try? client.measureQuality(id) }.value
        guard let quality else { return nil }
        let next = Self.connectionInfo(quality)
        await MainActor.run {
            if deviceDetail == id { connectionQuality = next }
        }
        return next
    }

    /// The same devices in the same order. The time a device was last seen and its Bluetooth signal are new
    /// on every poll, and nothing reads them from this list.
    private static func sameDevices(_ old: [NearbyDevice], _ new: [NearbyDevice]) -> Bool {
        guard old.count == new.count else { return false }
        for (before, after) in zip(old, new) {
            var after = after
            after.lastSeen = before.lastSeen
            after.rssi = before.rssi
            if after != before { return false }
        }
        return true
    }

    var pointerComputers: [NearbyDevice] {
        devices.filter { $0.trust == .trusted && $0.platform != .ios && $0.platform != .android && features.permissions.allows(.pointer, $0.deviceId) }
    }

    func syncPointer() {
        let trustedDevices = pointerComputers
        let ids = Set(trustedDevices.map(\.deviceId))
        var hosts: [UUID: String] = [:]
        for device in trustedDevices {
            if let host = device.lanService?.host, !host.isEmpty, host != "127.0.0.1" {
                hosts[device.deviceId] = host
            }
        }
        pointer.setHosts(hosts)
        pointer.setTrusted(ids)
        if pointerTarget == nil || (pointerTarget.map { !ids.contains($0) } ?? true) {
            let next = ids.count == 1 ? ids.first : nil
            if pointerTarget != next {
                pointerTarget = next
            }
        }
        pointer.setTarget(pointerTarget)
        pointer.setKeyboard(sharedPointerEnabled && sharedKeyboardEnabled)
        if let identity = localIdentity() {
            pointer.setEnabled(sharedPointerEnabled, id: identity.id, name: identity.name)
        }
        pushUdpIdentity()
    }

    private var installDesktop: ((Data, @escaping (UUID, Data) -> Data?) -> Void)?

    func bindPointerInput(_ key: @escaping (UInt16, Bool, UInt8) -> Void) {
        pointer.onKey = { code, down, modifiers in
            DispatchQueue.main.async {
                key(code, down, modifiers)
            }
        }
    }

    func bindDesktop(_ install: @escaping (Data, @escaping (UUID, Data) -> Data?) -> Void) {
        installDesktop = install
        pushUdpIdentity()
    }

    private func pushUdpIdentity() {
        guard let key = try? client?.devicePublicKey() else { return }
        let agree: (UUID, Data) -> Data? = { [weak self] id, context in
            self?.agreeUdp(id: id, context: context)
        }
        installDesktop?(key, agree)
        pointer.setCipher(publicKey: key, agree: agree)
    }

    /// The screen and pointer key for one session: only the core decides, from trust.json, whether `id` is
    /// trusted. The app's own list also holds blocked devices.
    private func agreeUdp(id: UUID, context: Data) -> Data? {
        try? client?.udpKey(id, context: context)
    }

    /// The computers that hear where this Mac keeps them: the one the pointer goes to, or every computer
    /// of the pointer while none is chosen.
    private func placeReceivers() -> [UUID] {
        if let pointerTarget { return [pointerTarget] }
        return pointerComputers.map(\.deviceId)
    }

    /// The other computer was placed later than here: show its choice, mirrored, without sending it back as new.
    private func adoptPlace(_ place: PointerPlace) {
        guard place.stamp > pointerSideStamp else { return }
        pointerSideStamp = place.stamp
        adoptingPlace = true
        defer { adoptingPlace = false }
        if pointerSide == place.side {
            UserDefaults.standard.set(Int(pointerSideStamp), forKey: "Nexus.pointerSideStamp")
        } else {
            pointerSide = place.side
        }
        record("[POINTER] \(place.side.rawValue) from the other computer")
    }

    func selectPointer(_ id: UUID) {
        pointerTarget = id
        pointer.setTarget(id)
    }

    private func apply(_ event: NexusEventModel) {
        switch event {
        case .deviceFound(let id, let name, let platform):
            record("[DISCOVERY] \(name) · \(platform)")
            refresh()
            features.greet(id)
        case .deviceLost(let id):
            features.trackpad.release(id)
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
            if state == "removed" || state == "blocked" { features.forget(id) }
            if state != "trusted" { features.trackpad.release(id) }
            record("[PAIRING] \(peerNames[id] ?? "Device") is \(state)")
            refresh()
        case .pairingRequested(let id, let name, let platform, let fingerprint, let code):
            record("[PAIRING] \(name) wants to connect")
            pairings.add(PairingPrompt(deviceId: id, deviceName: name, platform: platform, fingerprintHex: fingerprint, code: code))
            if pairingPrompt == nil || pairingPrompt?.deviceId == id, pairings.shown?.deviceId == id {
                pairingPrompt = pairings.shown
            }
        case .transferRequested(let peer, let transfer, let fileName, let bytes):
            fileNames[transfer] = fileName
            if features.takesTransfer(from: peer) {
                // Photos this Mac asked the phone for: no prompt.
                peerNames[peer] = devices.first { $0.deviceId == peer }?.deviceName ?? String(localized: "Device")
                try? client?.setSaveDirectory(saveDirectory)
                try? client?.decideTransfer(id: transfer, accept: true)
                transfers[transfer] = snapshot(id: transfer, peer: peerNames[peer] ?? "", file: fileName, done: 0, total: bytes, speed: 0, eta: nil, phase: .transferring, status: String(localized: "Receiving"), direction: .incoming)
                return
            }
            peerNames[peer] = devices.first { $0.deviceId == peer }?.deviceName ?? peerNames[peer] ?? String(localized: "Device")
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
            let peer = peerNames[progress.peerID].flatMap { $0.isEmpty ? nil : $0 } ?? existing?.peerName ?? ""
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
            let now = Date()
            let interval = verboseLogs ? 1.0 : 5.0
            if loggedProgress[progress.id].map({ now.timeIntervalSince($0) >= interval }) ?? true {
                loggedProgress[progress.id] = now
                let verb = direction == .incoming ? String(localized: "Receiving") : String(localized: "Sending")
                record("[TRANSFER] \(verb) \(file) · \(ByteFormat.format(Int64(progress.bytesDone))) / \(ByteFormat.format(Int64(progress.bytesTotal)))")
            }
        case .transferCompleted(let id, _, let paths):
            if stoppedTransfers.contains(id) { return }
            record("[TRANSFER] completed \(fileNames[id] ?? "file")")
            // Only a received transfer has saved paths. A trusted device sends without asking, so the
            // transfer may not have been marked incoming yet.
            if !paths.isEmpty {
                transfers[id]?.direction = .incoming
                transfers[id]?.savedPaths = paths
            }
            let incoming = transfers[id]?.direction == .incoming
            update(id, phase: .completed, status: String(localized: "Completed"))
            if incoming {
                TransferChime.received()
            } else {
                TransferChime.sent()
            }
            refresh()
        case .transferFailed(let id, let message):
            withdrawOffer(id)
            if stoppedTransfers.contains(id) {
                update(id, phase: .cancelled, status: String(localized: "Cancelled"))
                return
            }
            record("[ERROR] \(message)")
            update(id, phase: .failed, status: message)
            statusMessage = message
        case .transferCancelled(let id):
            withdrawOffer(id)
            stoppedTransfers.insert(id)
            record("[TRANSFER] cancelled \(fileNames[id] ?? "file")")
            update(id, phase: .cancelled, status: String(localized: "Cancelled"))
        case .error(let message):
            if !message.isEmpty {
                record("[ERROR] \(message)")
            }
        case .clipboard(let from, let text):
            guard clipboardEnabled, features.permissions.allows(.clipboard, from) else { break }
            clipboard.receive(text)
            rememberClipboardText(text, from: from)
        case .clipboardImage(let from, let path):
            let url = URL(fileURLWithPath: path)
            guard clipboardEnabled, features.permissions.allows(.clipboard, from) else {
                try? FileManager.default.removeItem(at: url)
                break
            }
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                clipboard.receiveImage(data)
                rememberClipboardImage(data, from: from)
            }
            try? FileManager.default.removeItem(at: url)
        case .find(_, let packet):
            receiveFind(packet)
        case .dragFiles(let id, _, let paths):
            record("[TRANSFER] dragged \(paths.count) item(s) ready to drop")
            pointer.filesReady(from: id, paths: paths)
        case .deviceStatusRequested(let id):
            replyToDeviceStatus(from: id)
        case .deviceStatus(let id, let model, let system, let state, let percent):
            let value = percent == UInt64.max ? nil : Int(percent)
            deviceDetails[id] = DeviceDetails(model: DeviceFacts.present(model), system: system, percent: value, state: state, updated: Date())
            DeviceDetailStore.write(deviceDetails, to: deviceDetailFile)
        case .feature(let id, let feature, let json):
            features.receive(from: id, feature: feature, json: json)
        case .webScreen(let json):
            if remoteDesktop().handleScreen(json: json) { break }
            webScreen?.handle(json: json)
        case .webInput(let json):
            if remoteDesktop().handleInput(json: json) { break }
            let input = webInput
            DispatchQueue.global(qos: .userInteractive).async {
                input.handle(json)
            }
        case .webMedia(let json):
            handleWebMedia(json)
        case .webSound(let action):
            switch action {
            case "start":
                startBrowserSound()
            case "mute":
                features.streaming.setWebMute(true)
            case "unmute":
                features.streaming.setWebMute(false)
            default:
                webSoundOn = false
                features.streaming.stopWebSound()
            }
        case .other:
            break
        }
    }

    private static let logClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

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
        if appleDirect?.owns(device) == true { transports.insert(.direct) }
        let viaDirect = client?.directActive(device.id) == true
        if viaDirect { transports.insert(.direct) }
        if device.lan || viaDirect, !device.host.isEmpty, device.port != 0 {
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
            lanService: (device.lan || viaDirect) && !device.host.isEmpty ? LANService(name: device.name, type: "_nexus._tcp", domain: "local.", host: device.host, port: device.port) : nil,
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

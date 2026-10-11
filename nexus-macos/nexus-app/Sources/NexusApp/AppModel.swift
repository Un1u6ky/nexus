import AppKit
import Combine
import CryptoKit
import Darwin
import NexusClipboardSync
import NexusCore
import NexusSharedPointer
import NexusFFI
import NexusFeatureMenu
import NexusFileTransfer
import SwiftUI

struct ClipboardHistoryItem: Identifiable {
    let id: UUID
    let text: String?
    let image: Data?
    let thumbnail: NSImage?
}

enum AppArea: String, CaseIterable, Identifiable {
    case fileTransfer = "File transfer"
    case remoteDesktop = "Remote desktop"
    case clipboardSync = "Clipboard sync"
    case sharedPointer = "Shared pointer"

    var id: String { rawValue }
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case nearby = "Nearby"
    case trusted = "Trusted"
    case log = "Log"
    case settings = "Settings"

    var id: String { rawValue }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var devices: [NearbyDevice] = []
    @Published var selectedID: UUID?
    @Published var transfers: [UUID: TransferSnapshot] = [:]
    @Published var pairingPrompt: PairingPrompt?
    @Published var incomingOffer: IncomingOffer?
    @Published var trusted: [TrustedDeviceRecord] = []
    @Published var logs: [String] = []
    private var stoppedTransfers: Set<UUID> = []
    private var loggedProgress: [UUID: Date] = [:]
    @Published var startupError: String?
    @Published var statusMessage: String?
    @Published var verboseLogs = false
    @Published var saveDirectory: URL
    @Published var deviceName = ""
    @Published var nameDraft = ""
    @Published var section: SidebarSection = .nearby
    @Published var area: AppArea = .fileTransfer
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
            syncPointer()
        }
    }
    @Published var clipboardEnabled = true {
        didSet {
            guard clipboardEnabled != oldValue else { return }
            UserDefaults.standard.set(clipboardEnabled, forKey: "Nexus.clipboardEnabled")
            syncClipboardWatch()
        }
    }
    @Published var menuOpen = false
    @Published var importing = false
    @Published var choosingFolder = false
    @Published var dropTargeted = false
    @Published var relayAddressDraft = ""
    @Published var relayPortDraft = "7878"
    @Published var relayStatus = "Relay is off."
    @Published var hostedRelayPort: UInt16 = 0

    private var client: NexusClient?
    private let clipboard = ClipboardBoard()
    private let pointer = SharedPointerEngine()
    private var dataDirectory = URL(fileURLWithPath: "/")
    private var radio: BluetoothNearby?
    private var relayReady = false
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
        clipboard.onLocalCopy = { [weak self] payload in
            Task { @MainActor in
                switch payload {
                case .text(let text):
                    self?.sendClipboard(text)
                case .image(let data):
                    self?.sendClipboardImage(data)
                }
            }
        }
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
        loadClipboardHistory()
        do {
            let client = try NexusClient(
                dataDirectory: dataDirectory,
                deviceName: Host.current().localizedName ?? "Mac",
                saveDirectory: saveDirectory,
                autoAcceptPairing: false,
                autoAcceptFiles: false,
                loopbackOnly: false
            )
            try client.setCapabilities("file-transfer,clipboard")
            client.deliverOnMain = true
            client.onEvent = { [weak self] event in
                Task { @MainActor in
                    self?.apply(event)
                }
            }
            AppLog.shared.onAppend = { [weak self] line in
                Task { @MainActor in
                    self?.record(line)
                }
            }
            try client.start()
            self.client = client
            let identity = try client.identity()
            deviceName = identity.name
            if nameDraft.isEmpty {
                nameDraft = deviceName
            }
            applyRelay(dataDirectory)
            let radio = BluetoothNearby()
            radio.onNearby = { [weak client] sighting in
                try? client?.noteNearbyAt(id: sighting.id, name: sighting.name, platform: sighting.platform, fingerprint: "", hosts: sighting.hosts, listenPort: sighting.listenPort, relayPort: sighting.relayPort)
            }
            radio.start(id: identity.id, name: identity.name, listenPort: client.listeningPort, relayPort: client.relayPort)
            self.radio = radio
            refresh()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.refresh()
                }
            }
        } catch {
            startupError = (error as? NexusError)?.userMessage ?? "Nexus could not start."
        }
    }

    func selectArea(_ area: AppArea) {
        plannedFeature = nil
        self.area = area
        syncClipboardWatch()
    }

    func selectPlanned(_ feature: PlannedFeature) {
        plannedFeature = feature
        syncClipboardWatch()
    }

    func syncClipboardWatch() {
        let trusted = clipboardEnabled && devices.contains { $0.trust == .trusted }
        clipboard.setWatching(trusted)
    }

    func sendClipboard(_ text: String) {
        guard clipboardEnabled else { return }
        let targets = devices.filter { $0.trust == .trusted }
        guard !targets.isEmpty else { return }
        guard !text.isEmpty, text.utf8.count <= 200 * 1024 * 1024 else {
            statusMessage = "That text is too long to sync."
            return
        }
        rememberClipboardText(text)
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
                    let message = (error as? NexusError)?.userMessage ?? "The clipboard could not be sent."
                    await MainActor.run { self.statusMessage = message }
                }
            }
        }
    }

    func sendClipboardImage(_ data: Data) {
        guard clipboardEnabled else { return }
        let targets = devices.filter { $0.trust == .trusted }
        guard !targets.isEmpty else { return }
        guard !data.isEmpty, data.count <= 200 * 1024 * 1024 else {
            statusMessage = "That photo is too large to sync."
            return
        }
        rememberClipboardImage(data)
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
                    let message = (error as? NexusError)?.userMessage ?? "The photo could not be sent."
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
        if let image = item.image, !image.isEmpty {
            clipboard.receiveImage(image)
            clipboardPreview = image
            clipboardText = ""
        } else if let text = item.text, !text.isEmpty {
            clipboard.receive(text)
            clipboardText = text
            clipboardPreview = nil
        }
        statusMessage = nil
    }

    private func rememberClipboardText(_ text: String) {
        if clipboardHistory.first?.image == nil, clipboardHistory.first?.text == text {
            clipboardText = text
            clipboardPreview = nil
            return
        }
        var next = clipboardHistory
        next.insert(ClipboardHistoryItem(id: UUID(), text: text, image: nil, thumbnail: nil), at: 0)
        clipboardHistory = Self.trimmed(next)
        clipboardText = text
        clipboardPreview = nil
        saveClipboardHistory()
    }

    private func rememberClipboardImage(_ data: Data) {
        if let latest = clipboardHistory.first?.image, latest == data {
            clipboardPreview = data
            clipboardText = ""
            return
        }
        var next = clipboardHistory
        next.insert(ClipboardHistoryItem(id: UUID(), text: nil, image: data, thumbnail: Self.thumbnail(data)), at: 0)
        clipboardHistory = Self.trimmed(next)
        clipboardPreview = data
        clipboardText = ""
        saveClipboardHistory()
    }

    private struct StoredClipboardItem: Codable {
        var text: String?
        var image: String?
    }

    private struct StoredClipboardCopy: Sendable {
        var text: String?
        var image: Data?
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
                items.append(ClipboardHistoryItem(id: UUID(), text: nil, image: png, thumbnail: Self.thumbnail(png)))
            } else if let text = record.text, !text.isEmpty {
                items.append(ClipboardHistoryItem(id: UUID(), text: text, image: nil, thumbnail: nil))
            }
        }
        clipboardHistory = items
    }

    private func saveClipboardHistory() {
        let copies = clipboardHistory.prefix(10).map { StoredClipboardCopy(text: $0.text, image: $0.image) }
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
            for (index, copy) in copies.enumerated() {
                if let image = copy.image, !image.isEmpty {
                    let name = "\(index).png"
                    try image.write(to: directory.appendingPathComponent(name), options: .atomic)
                    records.append(StoredClipboardItem(text: nil, image: name))
                    keep.insert(name)
                } else if let text = copy.text, !text.isEmpty {
                    records.append(StoredClipboardItem(text: text, image: nil))
                }
            }
            if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "png" && !keep.contains(file.lastPathComponent) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            let data = try JSONEncoder().encode(records)
            try data.write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        } catch {
        }
    }

    private static func trimmed(_ items: [ClipboardHistoryItem]) -> [ClipboardHistoryItem] {
        items.count > 10 ? Array(items.prefix(10)) : items
    }

    private static func thumbnail(_ data: Data) -> NSImage? {
        guard let source = NSImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
        let scale = min(280 / source.size.width, 120 / source.size.height, 1)
        let target = NSSize(width: max(1, floor(source.size.width * scale)), height: max(1, floor(source.size.height * scale)))
        let thumb = NSImage(size: target)
        thumb.lockFocus()
        source.draw(in: NSRect(origin: .zero, size: target), from: NSRect(origin: .zero, size: source.size), operation: .copy, fraction: 1)
        thumb.unlockFocus()
        return thumb
    }

    func watchFilePaste(_ on: Bool) {
        if !on {
            if let pasteMonitor {
                NSEvent.removeMonitor(pasteMonitor)
            }
            pasteMonitor = nil
            return
        }
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
            if NSApp.keyWindow?.firstResponder is NSText { return event }
            self?.pasteCopiedFiles()
            return nil
        }
    }

    func pasteCopiedFiles() {
        let board = NSPasteboard.general
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else {
            statusMessage = "Copy a file first, then paste."
            return
        }
        send(urls: files)
    }

    func send(urls: [URL]) {
        guard let selectedID, let device = devices.first(where: { $0.deviceId == selectedID }) else { return }
        guard device.canSendFiles else { return }
        statusMessage = nil
        let deviceId = device.deviceId
        let deviceName = device.deviceName
        for url in urls {
            let client = client
            Task.detached {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    guard let client else { return }
                    await MainActor.run {
                        self.pendingFileNames.append(url.lastPathComponent)
                        self.peerNames[deviceId] = deviceName
                    }
                    let peer = try client.connectDevice(deviceId)
                    _ = try client.sendFile(path: url.path, to: peer)
                    await MainActor.run { self.refresh() }
                } catch {
                    let message = (error as? NexusError)?.userMessage ?? "The file could not be sent."
                    if message == "cancelled" { return }
                    await MainActor.run { self.statusMessage = message }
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
        if incomingOffer?.transferId == transferId {
            incomingOffer = nil
            try? client?.decideTransfer(id: transferId, accept: false)
        }
        update(transferId, phase: .cancelled, status: "Cancelled")
        record("[TRANSFER] cancelled")
    }

    func allowPairing() {
        guard let id = pairingPrompt?.deviceId else { return }
        pairingPrompt = nil
        try? client?.decidePairing(device: id, accept: true)
    }

    func rejectPairing() {
        guard let id = pairingPrompt?.deviceId else { return }
        pairingPrompt = nil
        try? client?.decidePairing(device: id, accept: false)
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
        refresh()
    }

    func blockTrusted(_ id: UUID) {
        try? client?.block(id)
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
            statusMessage = (error as? NexusError)?.userMessage ?? "The name could not be saved."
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
        if let found = try? client.devices() {
            devices = found.map(nearbyDevice)
            for device in found {
                peerNames[device.id] = device.name
            }
        }
        if let records = try? client.trusted() {
            trusted = records.map { record in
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
        }
        syncClipboardWatch()
        syncPointer()
    }

    func syncPointer() {
        let trustedDevices = devices.filter { $0.trust == .trusted }
        let ids = Set(trustedDevices.map(\.deviceId))
        var hosts: [UUID: String] = [:]
        for device in trustedDevices {
            if let host = device.lanService?.host, !host.isEmpty {
                hosts[device.deviceId] = host
            }
        }
        pointer.setHosts(hosts)
        pointer.setTrusted(ids)
        if pointerTarget == nil || (pointerTarget.map { !ids.contains($0) } ?? true) {
            pointerTarget = ids.count == 1 ? ids.first : nil
        }
        pointer.setTarget(pointerTarget)
        if let identity = localIdentity() {
            pointer.setEnabled(sharedPointerEnabled, id: identity.id, name: identity.name)
        }
        pushUdpIdentity()
    }

    private var installDesktop: ((Data, @escaping (UUID, Data) -> Data?) -> Void)?

    func bindDesktop(_ install: @escaping (Data, @escaping (UUID, Data) -> Data?) -> Void) {
        installDesktop = install
        pushUdpIdentity()
    }

    private func pushUdpIdentity() {
        guard let key = try? client?.devicePublicKey() else { return }
        let agree: (UUID, Data) -> Data? = { [weak self] id, peer in
            self?.agreeUdp(id: id, peer: peer)
        }
        installDesktop?(key, agree)
        pointer.setCipher(publicKey: key, agree: agree)
    }

    private func agreeUdp(id: UUID, peer: Data) -> Data? {
        guard peer.count == 65, let client else { return nil }
        let hash = Data(SHA256.hash(data: peer))
        guard trusted.contains(where: { $0.deviceId == id && $0.publicKeyFingerprint == hash }) else { return nil }
        return try? client.agree(peer: peer)
    }

    func selectPointer(_ id: UUID) {
        pointerTarget = id
        pointer.setTarget(id)
    }

    private func apply(_ event: NexusEventModel) {
        switch event {
        case .deviceFound(_, let name, let platform):
            record("[DISCOVERY] \(name) · \(platform)")
            refresh()
        case .deviceLost(let id):
            record("[DISCOVERY] \(peerNames[id] ?? "A device") left")
            refresh()
        case .pairingCompleted(let id):
            record("[PAIRING] \(peerNames[id] ?? "Device") connected")
            refresh()
        case .trustChanged(let id, let state):
            record("[PAIRING] \(peerNames[id] ?? "Device") is \(state)")
            refresh()
        case .pairingRequested(let id, let name, let platform, let fingerprint):
            record("[PAIRING] \(name) wants to connect")
            pairingPrompt = PairingPrompt(deviceId: id, deviceName: name, platform: platform, fingerprintHex: fingerprint)
        case .transferRequested(let peer, let transfer, let fileName, let bytes):
            fileNames[transfer] = fileName
            peerNames[peer] = devices.first { $0.deviceId == peer }?.deviceName ?? peerNames[peer] ?? "Device"
            record("[TRANSFER] incoming \(fileName)")
            incomingOffer = IncomingOffer(
                transferId: transfer,
                peerName: peerNames[peer] ?? "Device",
                peerId: peer,
                files: [IncomingFile(index: 0, filename: fileName, size: Int64(bytes), mimeType: "application/octet-stream")]
            )
            transfers[transfer] = snapshot(id: transfer, peer: peerNames[peer] ?? "", file: fileName, done: 0, total: bytes, speed: 0, eta: nil, phase: .waitingForAcceptance, status: "Waiting", direction: .incoming)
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
                file = existing?.fileName ?? "File"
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
                status: direction == .incoming ? "Receiving" : "Sending",
                direction: direction
            )
            let now = Date()
            let interval = verboseLogs ? 1.0 : 5.0
            if loggedProgress[progress.id].map({ now.timeIntervalSince($0) >= interval }) ?? true {
                loggedProgress[progress.id] = now
                let verb = direction == .incoming ? "Receiving" : "Sending"
                record("[TRANSFER] \(verb) \(file) · \(ByteFormat.format(Int64(progress.bytesDone))) / \(ByteFormat.format(Int64(progress.bytesTotal)))")
            }
        case .transferCompleted(let id, _):
            if stoppedTransfers.contains(id) { return }
            record("[TRANSFER] completed \(fileNames[id] ?? "file")")
            update(id, phase: .completed, status: "Completed")
            refresh()
        case .transferFailed(let id, let message):
            if stoppedTransfers.contains(id) {
                update(id, phase: .cancelled, status: "Cancelled")
                return
            }
            record("[ERROR] \(message)")
            update(id, phase: .failed, status: message)
            statusMessage = message
        case .transferCancelled(let id):
            stoppedTransfers.insert(id)
            record("[TRANSFER] cancelled \(fileNames[id] ?? "file")")
            update(id, phase: .cancelled, status: "Cancelled")
        case .error(let message):
            if !message.isEmpty {
                record("[ERROR] \(message)")
            }
        case .clipboard(_, let text):
            guard clipboardEnabled else { break }
            clipboard.receive(text)
            rememberClipboardText(text)
        case .clipboardImage(_, let path):
            guard clipboardEnabled else { break }
            let url = URL(fileURLWithPath: path)
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                clipboard.receiveImage(data)
                rememberClipboardImage(data)
            }
            try? FileManager.default.removeItem(at: url)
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

    func startHostedRelay() {
        let trimmed = relayPortDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(trimmed), port != 0 else {
            relayStatus = "Enter a port from 1 to 65535."
            return
        }
        do {
            let actual = try client?.hostRelay(port) ?? 0
            hostedRelayPort = actual
            relayPortDraft = String(actual)
            relayAddressDraft = ""
            relayStatus = "Relay is listening on port \(actual). Other computers use \(primaryIPv4()):\(actual)."
            relayReady = false
            try? String(actual).write(to: dataDirectory.appendingPathComponent("relay-listen.txt"), atomically: true, encoding: .utf8)
            let savedRelay = dataDirectory.appendingPathComponent("relay.txt")
            if (try? String(contentsOf: savedRelay, encoding: .utf8))?.hasPrefix("127.0.0.1:") == true {
                try? FileManager.default.removeItem(at: savedRelay)
            }
        } catch {
            relayStatus = (error as? NexusError)?.userMessage ?? "The relay could not start."
        }
    }

    func stopHostedRelay() {
        do {
            try client?.stopHostedRelay()
            hostedRelayPort = 0
            relayAddressDraft = ""
            relayStatus = "Relay is off."
            relayReady = false
            try? FileManager.default.removeItem(at: dataDirectory.appendingPathComponent("relay-listen.txt"))
            let savedRelay = dataDirectory.appendingPathComponent("relay.txt")
            if (try? String(contentsOf: savedRelay, encoding: .utf8))?.hasPrefix("127.0.0.1:") == true {
                try? FileManager.default.removeItem(at: savedRelay)
            }
        } catch {
            relayStatus = (error as? NexusError)?.userMessage ?? "The relay could not stop."
        }
    }

    func saveRelayAddress() {
        let text = relayAddressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try client?.setRelay(text)
            relayAddressDraft = text
            relayReady = !text.isEmpty
            try? text.write(to: dataDirectory.appendingPathComponent("relay.txt"), atomically: true, encoding: .utf8)
            relayStatus = text.isEmpty ? "This computer is not using a relay." : "This computer uses \(text)."
        } catch {
            relayStatus = (error as? NexusError)?.userMessage ?? "The relay address could not be used."
        }
    }

    private func applyRelay(_ dataDirectory: URL) {
        let listenFile = dataDirectory.appendingPathComponent("relay-listen.txt")
        if let listenText = try? String(contentsOf: listenFile, encoding: .utf8),
           let listenPort = UInt16(listenText.trimmingCharacters(in: .whitespacesAndNewlines)),
           listenPort != 0 {
            relayPortDraft = String(listenPort)
            startHostedRelay()
        }
        let fromEnv = ProcessInfo.processInfo.environment["NEXUS_RELAY"]
        let file = try? String(contentsOf: dataDirectory.appendingPathComponent("relay.txt"), encoding: .utf8)
        let text = (fromEnv ?? file)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, !text.hasPrefix("127.0.0.1:"), text != relayAddressDraft else { return }
        do {
            try client?.setRelay(text)
            relayAddressDraft = text
            relayReady = true
            relayStatus = "This computer uses \(text)."
        } catch {
            statusMessage = (error as? NexusError)?.userMessage ?? "The relay address could not be used."
        }
    }

    private func primaryIPv4() -> String {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return "127.0.0.1" }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let item = cursor {
            let flags = Int32(item.pointee.ifa_flags)
            if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = item.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) {
                var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &ip, &buffer, socklen_t(INET_ADDRSTRLEN))
                let text = String(cString: buffer)
                if text != "0.0.0.0" { return text }
            }
            cursor = item.pointee.ifa_next
        }
        return "127.0.0.1"
    }

    private func nearbyDevice(_ device: NexusDevice) -> NearbyDevice {
        var transports = Set<TransportKind>()
        if !device.host.isEmpty, device.port != 0 {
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
            lanService: device.host.isEmpty ? nil : LANService(name: device.name, type: "_nexus._tcp", domain: "local.", host: device.host, port: device.port),
            trust: TrustState(rawValue: device.trust.rawValue) ?? .unknown,
            online: device.online,
            tunnelReady: relayReady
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

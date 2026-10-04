import Combine
import NexusCore
import NexusFFI
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case nearby = "Nearby"
    case trusted = "Trusted"
    case log = "Log"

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
    @Published var startupError: String?
    @Published var statusMessage: String?
    @Published var verboseLogs = false
    @Published var saveDirectory: URL
    @Published var deviceName = ""
    @Published var nameDraft = ""
    @Published var section: SidebarSection = .nearby
    @Published var importing = false
    @Published var choosingFolder = false
    @Published var dropTargeted = false

    private var client: NexusClient?
    private var radio: BluetoothNearby?
    private var relayReady = false
    private var pollTimer: Timer?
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
    }

    func start() {
        guard !started else { return }
        started = true
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support")
        let dataDirectory = support.appendingPathComponent("Nexus", isDirectory: true)
        do {
            let client = try NexusClient(
                dataDirectory: dataDirectory,
                deviceName: Host.current().localizedName ?? "Mac",
                saveDirectory: saveDirectory,
                autoAcceptPairing: false,
                autoAcceptFiles: false,
                loopbackOnly: false
            )
            client.deliverOnMain = true
            client.onEvent = { [weak self] event in
                Task { @MainActor in
                    self?.apply(event)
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
                    await MainActor.run { self.statusMessage = message }
                }
            }
        }
    }

    func cancel(_ transferId: UUID) {
        client?.cancelTransfer(transferId)
        if var snapshot = transfers[transferId] {
            snapshot.phase = .cancelled
            snapshot.statusText = "Cancelled"
            transfers[transferId] = snapshot
        }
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

    private func refresh() {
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
                    platform: DevicePlatform(rawValue: devices.first { $0.deviceId == record.id }?.platform.rawValue ?? "macos") ?? .macos,
                    publicKeyFingerprint: hexData(record.fingerprint),
                    certificateFingerprint: Data(),
                    state: TrustState(rawValue: record.state.rawValue) ?? .unknown
                )
            }
        }
    }

    private func apply(_ event: NexusEventModel) {
        switch event {
        case .deviceFound, .deviceLost, .pairingCompleted, .trustChanged:
            refresh()
        case .pairingRequested(let id, let name, let platform, let fingerprint):
            pairingPrompt = PairingPrompt(deviceId: id, deviceName: name, platform: platform, fingerprintHex: fingerprint)
        case .transferRequested(let peer, let transfer, let fileName, let bytes):
            fileNames[transfer] = fileName
            peerNames[peer] = devices.first { $0.deviceId == peer }?.deviceName ?? peerNames[peer] ?? "Device"
            incomingOffer = IncomingOffer(
                transferId: transfer,
                peerName: peerNames[peer] ?? "Device",
                peerId: peer,
                files: [IncomingFile(index: 0, filename: fileName, size: Int64(bytes), mimeType: "application/octet-stream")]
            )
            transfers[transfer] = snapshot(id: transfer, peer: peerNames[peer] ?? "", file: fileName, done: 0, total: bytes, speed: 0, eta: nil, phase: .waitingForAcceptance, status: "Waiting", direction: .incoming)
        case .transferProgress(let progress):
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
        case .transferCompleted(let id, _):
            update(id, phase: .completed, status: "Completed")
            refresh()
        case .transferFailed(let id, let message):
            update(id, phase: .failed, status: message)
            statusMessage = message
        case .transferCancelled(let id):
            update(id, phase: .cancelled, status: "Cancelled")
        case .error(let message):
            if !message.isEmpty {
                logs.append(message)
            }
        case .other:
            break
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

    private func applyRelay(_ dataDirectory: URL) {
        let fromEnv = ProcessInfo.processInfo.environment["NEXUS_RELAY"]
        let file = try? String(contentsOf: dataDirectory.appendingPathComponent("relay.txt"), encoding: .utf8)
        let text = (fromEnv ?? file)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return }
        do {
            try client?.setRelay(text)
            relayReady = true
        } catch {
            statusMessage = (error as? NexusError)?.userMessage ?? "The relay address could not be used."
        }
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

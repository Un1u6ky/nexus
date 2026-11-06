import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The tabs at the bottom of the screen. Each one shows one or two pages.
enum AppTab: Hashable {
    case devices, files, clipboard, media, find

    init(_ area: AppArea) {
        switch area {
        case .devices, .device: self = .devices
        case .fileTransfer: self = .files
        case .clipboardSync: self = .clipboard
        case .remoteCamera, .remoteAudio: self = .media
        case .findDevice: self = .find
        }
    }

    var area: AppArea {
        switch self {
        case .devices: return .devices
        case .files: return .fileTransfer
        case .clipboard: return .clipboardSync
        case .media: return .remoteCamera
        case .find: return .findDevice
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: tab) {
            page("Devices") { devicesPage }
                .tabItem { Label("Devices", systemImage: "checkmark.shield") }
                .badge(waitingCount)
                .tag(AppTab.devices)
            page("Files") { filesPage }
                .tabItem { Label("Files", systemImage: "arrow.up.arrow.down.circle") }
                .tag(AppTab.files)
            page("Clipboard") { clipboardPage }
                .tabItem { Label("Clipboard", systemImage: "doc.on.clipboard") }
                .tag(AppTab.clipboard)
            page("Camera & Mic") { mediaPage }
                .tabItem { Label("Camera & Mic", systemImage: "video") }
                .tag(AppTab.media)
            page("Find") { findPage }
                .tabItem { Label("Find", systemImage: "speaker.wave.3") }
                .tag(AppTab.find)
        }
        .task { model.start() }
        .onChange(of: scenePhase) { _, phase in
            model.sceneChanged(to: phase)
        }
        .sheet(isPresented: $model.settingsOpen) {
            SettingsView(model: model)
        }
        .sheet(item: $model.pairingPrompt) { prompt in
            PairingSheet(prompt: prompt, allow: model.allowPairing, reject: model.rejectPairing)
        }
        .sheet(item: $model.incomingOffer) { offer in
            IncomingSheet(offer: offer, directory: model.saveDirectory, accept: model.acceptIncoming, decline: model.declineIncoming, chooseDirectory: model.chooseSaveDirectory)
        }
        .fileImporter(isPresented: $model.importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                model.send(urls: urls)
            }
        }
        .sheet(isPresented: $model.choosingShareTarget) {
            ShareTargetSheet(devices: model.devices.filter(\.canSendFiles)) { device in
                model.sendShared(to: device.deviceId)
            }
        }
    }

    private var tab: Binding<AppTab> {
        Binding(
            get: { AppTab(model.area) },
            set: { tab in
                guard tab != AppTab(model.area) else { return }
                model.selectArea(tab.area)
            }
        )
    }

    private var waitingCount: Int {
        model.devices.filter { $0.trust == .unknown }.count
    }

    /// One tab: its own navigation stack, a large title, and the Settings button.
    private func page<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            model.settingsOpen = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
        }
    }

    private var devicesPage: some View {
        DevicesPage(
            devices: model.devices,
            trusted: model.trusted,
            statusMessage: model.statusMessage,
            trusting: model.trusting,
            trust: model.trustDevice,
            removeTrusted: model.removeTrusted,
            blockTrusted: model.blockTrusted,
            refresh: model.refresh
        ) {
            DeviceScreen(localName: model.deviceName, local: model.localDevice, peers: model.deviceRows, caption: "This iPhone")
                .navigationTitle("Device info")
                .navigationBarTitleDisplayMode(.inline)
                .onAppear { model.selectArea(.device) }
                .onDisappear {
                    if model.area == .device { model.selectArea(.devices) }
                }
        }
    }

    private var filesPage: some View {
        FileTransferView(
            section: $model.section,
            startupError: model.startupError,
            devices: model.devices,
            selectedID: $model.selectedID,
            sendShared: { model.sendShared(to: $0) },
            refresh: model.refresh,
            logs: model.logs,
            selectedDevice: model.selectedDevice,
            setImporting: { model.importing = true },
            statusMessage: $model.statusMessage,
            send: { model.send(urls: $0) },
            transfers: model.visibleTransfers,
            cancel: model.cancel,
            dismiss: model.dismiss
        )
    }

    private var clipboardPage: some View {
        ClipboardSyncView(
            peerNames: model.devices.filter { $0.trust == .trusted }.map(\.deviceName),
            enabled: $model.clipboardEnabled,
            status: model.statusMessage,
            history: model.clipboardHistory,
            paste: model.pasteClipboard,
            copy: model.copyClipboardItem
        )
    }

    private var mediaPage: some View {
        List {
            Section {
                CameraStatusView(detail: model.cameraDetail, cameraOn: model.cameraOn, connected: model.cameraConnected, stop: { model.stopCamera() })
            }
            Section {
                AudioStatusView(detail: model.audioDetail, microphoneOn: model.microphoneOn, connected: model.microphoneConnected, stop: { model.stopMicrophone() })
            } footer: {
                Text("A Mac, a Windows PC, or a Linux computer turns these on. Keep Nexus open on this iPhone while they run.")
            }
        }
        .listStyle(.insetGrouped)
    }

    private var findPage: some View {
        let platforms = Dictionary(model.findPeers.map { ($0.deviceId, $0.platform) }, uniquingKeysWith: { first, _ in first })
        return FindDeviceScreen(
            peers: model.findPeers.map { FindPeer(id: $0.deviceId, name: $0.deviceName) },
            mark: { peer in PlatformMark(platforms[peer.id] ?? .macos) },
            playingHere: model.findPlaying,
            play: model.playFind,
            stopRemote: model.stopRemoteFind,
            stopHere: model.stopLocalFind
        )
    }
}

private struct ShareTargetSheet: View {
    var devices: [NearbyDevice]
    var choose: (NearbyDevice) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(devices) { device in
                Button {
                    choose(device)
                    dismiss()
                } label: {
                    DeviceRow(device: device)
                }
            }
            .navigationTitle("Send to")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

private struct DevicesPage<Info: View>: View {
    var devices: [NearbyDevice]
    var trusted: [TrustedDeviceRecord]
    var statusMessage: String?
    var trusting: UUID?
    var trust: (UUID) -> Void
    var removeTrusted: (UUID) -> Void
    var blockTrusted: (UUID) -> Void
    var refresh: () -> Void
    @ViewBuilder var info: () -> Info

    var body: some View {
        List {
            Section {
                NavigationLink {
                    info()
                } label: {
                    Label {
                        Text("Device info")
                    } icon: {
                        TileIcon(symbol: "info", color: .gray)
                    }
                }
            } footer: {
                Text("Model, system, and battery of this iPhone and of paired devices nearby.")
            }

            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                if waitingDevices.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.title3)
                            .foregroundStyle(.green)
                            .symbolEffect(.variableColor.iterative.reversing)
                        Text("Looking for new devices on this network…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(waitingDevices) { device in
                        DeviceLine(platform: device.platform, name: device.deviceName, detail: presence(device), online: device.online) {
                            if device.canSendFiles {
                                Button(trusting == device.deviceId ? "Waiting…" : "Confirm") {
                                    trust(device.deviceId)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(trusting != nil)
                            }
                        }
                    }
                }
            } header: {
                Text("Waiting")
            } footer: {
                Text("Confirm a device here before using it from the other tabs.")
            }

            Section {
                if confirmedRecords.isEmpty {
                    Text("Confirmed devices can be used from the other tabs.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(confirmedRecords) { record in
                        DeviceLine(platform: record.platform, name: record.deviceName, detail: platformName(record.platform), online: isOnline(record.deviceId)) {
                            EmptyView()
                        }
                        .swipeActions {
                            Button("Block", role: .destructive) { blockTrusted(record.deviceId) }
                            Button("Remove") { removeTrusted(record.deviceId) }
                                .tint(.gray)
                        }
                        .contextMenu {
                            Button("Remove", systemImage: "minus.circle") { removeTrusted(record.deviceId) }
                            Button("Block", systemImage: "hand.raised", role: .destructive) { blockTrusted(record.deviceId) }
                        }
                    }
                }
            } header: {
                Text("Confirmed")
            } footer: {
                if !confirmedRecords.isEmpty {
                    Text("Swipe left on a device to remove or block it.")
                }
            }

            Section("Blocked") {
                if blockedRecords.isEmpty {
                    Text("Blocked devices stay off the other tabs.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(blockedRecords) { record in
                        DeviceLine(platform: record.platform, name: record.deviceName.isEmpty ? "Blocked device" : record.deviceName, detail: platformName(record.platform), online: nil) {
                            Button("Unblock") { removeTrusted(record.deviceId) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { refresh() }
    }

    private var waitingDevices: [NearbyDevice] {
        devices.filter { $0.trust == .unknown }
    }

    private var confirmedRecords: [TrustedDeviceRecord] {
        trusted.filter { $0.state == .trusted }
    }

    private var blockedRecords: [TrustedDeviceRecord] {
        trusted.filter { $0.state == .blocked }
    }

    private func isOnline(_ id: UUID) -> Bool {
        devices.contains { $0.deviceId == id && $0.online }
    }

    private func presence(_ device: NearbyDevice) -> String {
        let link: String
        if device.transports.contains(.localNetwork) {
            link = "On the local network"
        } else if device.transports.contains(.bluetooth) {
            link = "Nearby via Bluetooth"
        } else {
            link = "Nearby"
        }
        return "\(platformName(device.platform)) · \(link)"
    }

    private func platformName(_ platform: DevicePlatform) -> String {
        switch platform {
        case .macos: return "Mac"
        case .windows: return "Windows"
        case .linux: return "Linux"
        case .ios: return "iOS"
        case .android: return "Android"
        }
    }
}

/// One device in a list: platform icon with an online dot, name, a short line, and its buttons.
private struct DeviceLine<Actions: View>: View {
    let platform: DevicePlatform
    let name: String
    let detail: String
    let online: Bool?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            PlatformMark(platform)
                .frame(width: 24, height: 24)
                .foregroundStyle(.tint)
                .overlay(alignment: .bottomTrailing) {
                    if let online {
                        StatusDot(online: online)
                            .offset(x: 4, y: 4)
                    }
                }
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.vertical, 2)
    }
}

/// A white symbol on a small coloured tile, as in the Settings app.
struct TileIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("This iPhone") {
                    TextField("Name", text: $model.nameDraft)
                    Button("Save name") { model.renameDevice(model.nameDraft) }
                        .disabled(model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section {
                    Text(model.saveDirectory.lastPathComponent)
                    Button("Choose folder") { model.choosingFolder = true }
                } header: {
                    Text("Save folder")
                } footer: {
                    Text("Incoming files are saved here.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $model.choosingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.chooseSaveDirectory(url)
                }
            }
        }
    }
}

private struct PairingSheet: View {
    let prompt: PairingPrompt
    let allow: () -> Void
    let reject: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(prompt.deviceName)
                    .font(.title2.bold())
                Text("\(prompt.platform) wants to pair. Compare this code on both screens. Allow asks for Face ID, Touch ID, or your passcode.")
                    .foregroundStyle(.secondary)
                Text(prompt.fingerprintHex)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                HStack {
                    Button("Reject", role: .destructive, action: reject)
                    Spacer()
                    Button("Allow", action: allow)
                        .buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Pair")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}


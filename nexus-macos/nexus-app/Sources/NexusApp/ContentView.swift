import AppKit
import NexusCore
import NexusFeatureMenu
import NexusFindDevice
import NexusFileTransfer
import NexusRemoteAudio
import NexusRemoteCamera
import NexusRemoteDesktop
import NexusSharedPointer
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var desktop: DesktopController

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                header
                if model.settingsOpen {
                    SettingsView(model: model)
                } else if let feature = model.plannedFeature {
                    PlannedFeatureView(feature: feature)
                } else if model.area == .fileTransfer {
                    fileTransfer
                } else if model.area == .remoteDesktop {
                    RemoteDesktopView(model: model, desktop: desktop)
                } else if model.area == .clipboardSync {
                    ClipboardSyncView(model: model)
                } else if model.area == .remoteCamera {
                    RemoteCameraView(
                        phones: model.cameraPhones,
                        selection: model.cameraSelection,
                        connection: model.cameraConnection,
                        camera: model.cameraState,
                        canStart: model.canStartCamera,
                        canStop: model.canStopCamera,
                        picture: model.cameraPlayback,
                        select: { model.cameraSelection = $0 },
                        start: model.startRemoteCamera,
                        stop: model.stopRemoteCamera
                    )
                } else if model.area == .findDevice {
                    FindDeviceScreen(
                        peers: model.findPeers,
                        playingHere: model.findPlaying,
                        play: model.playFind,
                        stopRemote: model.stopRemoteFind,
                        stopHere: model.stopLocalFind
                    )
                } else if model.area == .remoteAudio {
                    RemoteAudioView(
                        phones: model.audioPhones,
                        selection: model.audioSelection,
                        connection: model.audioConnection,
                        microphone: model.microphoneState,
                        level: model.microphoneLevel,
                        canStart: model.canStartAudio,
                        canStop: model.canStopAudio,
                        select: { model.audioSelection = $0 },
                        start: model.startRemoteAudio,
                        stop: model.stopRemoteAudio
                    )
                } else {
                    SharedPointerView(model: model)
                }
            }
            if model.menuOpen {
                Color.black.opacity(0.35)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onTapGesture { closeMenu() }
                    .transition(.opacity)
                areaDrawer
                    .frame(width: 280)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .transition(.move(edge: .leading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            model.bindDesktop { key, agree in
                desktop.setIdentity(publicKey: key, agree: agree)
            }
        }
        .task { model.start() }
        .sheet(item: $model.pairingPrompt) { prompt in
            PairingSheet(prompt: prompt, allow: model.allowPairing, reject: model.rejectPairing)
        }
        .sheet(item: $model.incomingOffer) { offer in
            IncomingSheet(
                offer: offer,
                directory: model.saveDirectory,
                accept: model.acceptIncoming,
                decline: model.declineIncoming,
                chooseFolder: { model.choosingFolder = true }
            )
        }
        .fileImporter(isPresented: $model.importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                model.send(urls: urls)
            }
        }
        .fileImporter(isPresented: $model.choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                _ = url.startAccessingSecurityScopedResource()
                model.chooseSaveDirectory(url)
            }
        }
    }

    private var showsSplit: Bool {
        !model.settingsOpen && model.plannedFeature == nil
    }

    private var paneTitle: String {
        if model.settingsOpen { return "Settings" }
        if let feature = model.plannedFeature { return feature.title }
        return model.area.rawValue
    }

    private var header: some View {
        Group {
            if showsSplit {
                HStack(spacing: 0) {
                    HStack(spacing: 12) {
                        menuButton
                        Text("Nexus")
                            .font(.headline)
                    }
                    .padding(.leading, 12)
                    .frame(width: 300, alignment: .leading)
                    paneTitleBar
                }
            } else {
                ZStack {
                    Text(paneTitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 12) {
                        menuButton
                        Text("Nexus")
                            .font(.headline)
                        Spacer()
                        settingsButton
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .padding(.vertical, 10)
    }

    private var paneTitleBar: some View {
        ZStack {
            Text(paneTitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack {
                Spacer()
                settingsButton
            }
            .padding(.trailing, 12)
        }
        .frame(maxWidth: .infinity)
    }

    private var menuButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { model.menuOpen = true }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 24, weight: .semibold))
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel("Menu")
    }

    private var settingsButton: some View {
        Button {
            model.settingsOpen.toggle()
        } label: {
            Image(systemName: model.settingsOpen ? "gearshape.fill" : "gearshape")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }

    private var areaDrawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nexus")
                    .font(.title2.bold())
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                ForEach(AppArea.allCases.filter { $0 != .remoteCamera }) { area in
                    featureButton(title: area.rawValue, symbol: areaIcon(area), selected: model.plannedFeature == nil && model.area == area) {
                        model.selectArea(area)
                    }
                }
                ForEach(PlannedFeature.all) { feature in
                    featureButton(title: feature.menuTitle, symbol: feature.symbol, selected: model.plannedFeature == feature) {
                        model.selectPlanned(feature)
                    }
                }
            }
        }
    }

    private func featureButton(title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            closeMenu()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .frame(width: 24)
                Text(title)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func areaIcon(_ area: AppArea) -> String {
        switch area {
        case .fileTransfer:
            return "arrow.left.arrow.right"
        case .remoteDesktop:
            return "display"
        case .clipboardSync:
            return "doc.on.clipboard"
        case .sharedPointer:
            return "cursorarrow.motionlines"
        case .remoteCamera:
            return "camera"
        case .remoteAudio:
            return "mic"
        case .findDevice:
            return "speaker.wave.3"
        }
    }

    private func closeMenu() {
        withAnimation(.easeInOut(duration: 0.22)) { model.menuOpen = false }
    }

    private var fileTransfer: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 300)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { model.watchFilePaste(true) }
        .onDisappear { model.watchFilePaste(false) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $model.section) {
                ForEach(SidebarSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            HStack {
                Spacer()
                Button("Refresh") { model.refresh() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)

            Group {
                switch model.section {
                case .nearby:
                    deviceList
                case .trusted:
                    TrustedDevicesView(model: model)
                case .log:
                    DebugLogView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            thisMac
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var deviceList: some View {
        List(selection: $model.selectedID) {
            if model.devices.isEmpty {
                ContentUnavailableView(
                    "No devices yet",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Computers running Nexus on this network show up here.")
                )
            } else {
                ForEach(model.devices) { device in
                    DeviceRow(device: device)
                        .tag(device.deviceId)
                }
            }
        }
    }

    private var thisMac: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Name", text: $model.nameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.renameDevice(model.nameDraft) }
            Button("Save name") { model.renameDevice(model.nameDraft) }
                .disabled(model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
    }

    @ViewBuilder
    private var detail: some View {
        if let error = model.startupError {
            ContentUnavailableView("Nexus could not start", systemImage: "exclamationmark.triangle", description: Text(error))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let device = model.selectedDevice {
            DeviceDetailView(
                device: device,
                transfers: model.visibleTransfers,
                dropTargeted: $model.dropTargeted,
                statusMessage: model.statusMessage,
                send: { model.importing = true },
                paste: { model.pasteCopiedFiles() },
                cancel: { model.cancel($0) },
                dismiss: { model.dismiss($0) },
                drop: { model.send(urls: $0) }
            )
        } else {
            ContentUnavailableView("Nexus", systemImage: "laptopcomputer", description: Text("Select a computer to send files."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct PlannedFeatureView: View {
    let feature: PlannedFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Not working")
                .foregroundStyle(.secondary)
            Text(feature.summary)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Devices are found on Wi-Fi, Ethernet, and mesh networks such as Tailscale.")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Launch at login", isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)
                    Text("Nexus opens when you sign in to this Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let note = model.launchAtLoginNote {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Save folder")
                        .font(.headline)
                    Text(model.saveDirectory.path)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Button("Choose folder") { model.choosingFolder = true }
                    Text("Incoming files are saved here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .frame(maxWidth: 560, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct DeviceRow: View {
    let device: NearbyDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.platform.symbol)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.deviceName)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        var parts = [device.platform.label]
        if device.transports.contains(.localNetwork) { parts.append("LAN") }
        if device.transports.contains(.bluetooth) { parts.append("BLE") }
        parts.append(device.online ? "Online" : "Offline")
        if !device.capabilities.isEmpty {
            parts.append(device.capabilities.map(\.rawValue).joined(separator: ", "))
        }
        switch device.trust {
        case .trusted: parts.append("Trusted")
        case .blocked: parts.append("Blocked")
        case .unknown: break
        }
        return parts.joined(separator: " · ")
    }
}

private struct DeviceDetailView: View {
    let device: NearbyDevice
    let transfers: [TransferSnapshot]
    @Binding var dropTargeted: Bool
    let statusMessage: String?
    let send: () -> Void
    let paste: () -> Void
    let cancel: (UUID) -> Void
    let dismiss: (UUID) -> Void
    let drop: ([URL]) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(device.deviceName)
                        .font(.largeTitle.bold())
                    Text(connectionText)
                        .foregroundStyle(.secondary)
                }
                if device.canSendFiles {
                    dropZone
                    HStack {
                        Button("Send files", action: send)
                            .keyboardShortcut("o", modifiers: .command)
                        Button("Paste", action: paste)
                    }
                } else if device.trust == .blocked {
                    Text("This device is blocked.")
                } else {
                    Text("Nexus can see this computer over Bluetooth, but it has not shared an address yet.")
                        .foregroundStyle(.secondary)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .foregroundStyle(.red)
                }
                ForEach(transfers) { transfer in
                    TransferProgressView(snapshot: transfer, cancel: { cancel(transfer.id) }, dismiss: { dismiss(transfer.id) })
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var connectionText: String {
        if device.transports.contains(.localNetwork) {
            if let host = device.lanService?.host, let port = device.lanService?.port {
                return "On the local network · \(host):\(port)"
            }
            return "On the local network"
        }
        return "Nearby via Bluetooth"
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6]))
            .background(dropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
            .frame(height: 120)
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.doc")
                    Text("Drop files or a folder")
                }
                .foregroundStyle(.secondary)
            }
            .onDrop(of: [.fileURL, .folder], isTargeted: $dropTargeted) { providers in
                load(providers)
            }
    }

    private func load(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            let type: String?
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                type = UTType.fileURL.identifier
            } else if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
                type = UTType.folder.identifier
            } else {
                type = nil
            }
            guard let type else { continue }
            accepted = true
            provider.loadItem(forTypeIdentifier: type) { item, _ in
                let url: URL?
                if let urlItem = item as? URL {
                    url = urlItem
                } else if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = nil
                }
                if let url {
                    DispatchQueue.main.async {
                        drop([url])
                    }
                }
            }
        }
        return accepted
    }
}

private struct TransferProgressView: View {
    let snapshot: TransferSnapshot
    let cancel: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(snapshot.peerName)
                    .font(.headline)
                Spacer()
                if snapshot.phase.isTerminal {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove")
                }
            }
            Text(snapshot.fileName)
            ProgressView(value: snapshot.fraction)
            Text("\(ByteFormat.format(snapshot.bytesDone)) / \(ByteFormat.format(snapshot.bytesTotal))")
                .monospacedDigit()
            HStack {
                Text(snapshot.statusText)
                if snapshot.speedBytesPerSecond > 1, !snapshot.phase.isTerminal {
                    Text("· \(ByteFormat.format(Int64(snapshot.speedBytesPerSecond)))/s")
                }
                if let eta = snapshot.etaSeconds, !snapshot.phase.isTerminal {
                    Text("· \(etaText(eta))")
                }
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if !snapshot.phase.isTerminal {
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func etaText(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds.rounded())) s left" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min left" }
        return "\(minutes / 60) h \(minutes % 60) min left"
    }
}

private struct PairingSheet: View {
    let prompt: PairingPrompt
    let allow: () -> Void
    let reject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(prompt.deviceName) wants to connect")
                .font(.title2.bold())
            Text("\(prompt.platform) · \(prompt.fingerprintHex.prefix(16))")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
            Text("Allow this computer only if you recognize it. Trust is tied to its key, not its name. Allow asks for Touch ID or your password.")
            HStack {
                Spacer()
                Button("Reject", role: .cancel, action: reject)
                    .keyboardShortcut(.cancelAction)
                Button("Allow", action: allow)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

private struct IncomingSheet: View {
    let offer: IncomingOffer
    let directory: URL
    let accept: () -> Void
    let decline: () -> Void
    let chooseFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(offer.peerName) wants to send:")
                .font(.title2.bold())
            ForEach(offer.files) { file in
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.filename)
                    Text(ByteFormat.format(file.size))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(directory.lastPathComponent)
                    .lineLimit(1)
                Button("Choose folder…", action: chooseFolder)
            }
            .font(.callout)
            HStack {
                Spacer()
                Button("Decline", role: .cancel, action: decline)
                    .keyboardShortcut(.cancelAction)
                Button("Accept", action: accept)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

struct TrustedDevicesView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List(model.trusted) { record in
            VStack(alignment: .leading, spacing: 6) {
                Text(record.deviceName)
                Text("\(record.platform.label) · \(record.state.rawValue) · \(record.publicKeyFingerprint.prefix(4).map { String(format: "%02x", $0) }.joined())")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Remove") { model.removeTrusted(record.deviceId) }
                    Button("Block") { model.blockTrusted(record.deviceId) }
                        .disabled(record.state == .blocked)
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        }
    }
}

struct DebugLogView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Verbose", isOn: Binding(
                get: { model.verboseLogs },
                set: { model.setVerbose($0) }
            ))
            .padding(.horizontal, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if model.logs.isEmpty {
                            Text("Events from discovery, pairing, and transfers show up here.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(model.logs.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .onChange(of: model.logs.count) { _, _ in
                    if let last = model.logs.indices.last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }
        }
    }
}

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .topLeading) {
            NavigationStack {
                screen
                    .navigationTitle("Nexus")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                model.menuOpen.toggle()
                            } label: {
                                Image(systemName: "line.3.horizontal")
                                    .font(.system(size: 22, weight: .semibold))
                                    .frame(width: 36, height: 32)
                            }
                            .accessibilityLabel("Menu")
                        }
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
        .overlay {
            GeometryReader { geo in
                let menuWidth = geo.size.width * 0.55
                ZStack(alignment: .leading) {
                    Color.black.opacity(model.menuOpen ? 0.35 : 0)
                        .onTapGesture { model.menuOpen = false }
                    MenuDrawer(area: model.area) { area in
                        model.selectArea(area)
                        model.menuOpen = false
                    }
                    .frame(width: menuWidth, height: geo.size.height, alignment: .top)
                    .background(Color(.systemBackground))
                    .offset(x: model.menuOpen ? 0 : -menuWidth)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()
            .allowsHitTesting(model.menuOpen)
            .accessibilityHidden(!model.menuOpen)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: model.menuOpen)
        .task { model.start() }
        .onChange(of: scenePhase) { _, phase in
            model.setActive(phase == .active)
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

    @ViewBuilder
    private var screen: some View {
        if model.area == .fileTransfer {
            FileTransferView(model: model)
        } else if model.area == .remoteCamera {
            CameraStatusView(model: model)
        } else if model.area == .remoteAudio {
            AudioStatusView(model: model)
        } else if model.area == .findDevice {
            FindDeviceScreen(model: model)
        } else {
            ClipboardSyncView(model: model)
        }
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

private struct MenuDrawer: View {
    var area: AppArea
    var choose: (AppArea) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nexus")
                .font(.title2.bold())
                .padding(.horizontal, 20)
                .padding(.top, 64)
                .padding(.bottom, 12)
            ForEach(AppArea.allCases) { item in
                Button {
                    choose(item)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: menuSymbol(item))
                            .frame(width: 24)
                        Text(item.rawValue)
                        Spacer()
                    }
                    .foregroundStyle(area == item ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(area == item ? Color.accentColor.opacity(0.14) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private func menuSymbol(_ item: AppArea) -> String {
        switch item {
        case .fileTransfer:
            return "arrow.left.arrow.right"
        case .clipboardSync:
            return "doc.on.clipboard"
        case .remoteCamera:
            return "camera"
        case .remoteAudio:
            return "mic"
        case .findDevice:
            return "speaker.wave.3"
        }
    }
}

private struct FindDeviceScreen: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Play a sound on a trusted device that is nearby. This iPhone does not search for itself.")
                .foregroundStyle(.secondary)
            if model.findPlaying {
                HStack {
                    Text("This iPhone is playing a sound.")
                    Spacer()
                    Button("Stop") { model.stopLocalFind() }
                }
            }
            if model.findPeers.isEmpty {
                Text("No trusted device is nearby.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.findPeers) { device in
                    HStack {
                        Text(device.deviceName)
                        Spacer()
                        Button("Play sound") { model.playFind(device.deviceId) }
                        Button("Stop") { model.stopRemoteFind(device.deviceId) }
                    }
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

private struct CameraStatusView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.cameraDetail)
                .font(.title3)
            Text("Camera: \(model.cameraOn ? "On" : "Off")")
            Text("Connection: \(model.cameraConnected ? "Connected" : "Not connected")")
            Button("Stop") { model.stopCamera() }
                .disabled(!model.cameraConnected)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

private struct AudioStatusView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.audioDetail)
                .font(.title3)
            Text("Microphone: \(model.microphoneOn ? "On" : "Off")")
            Text("Connection: \(model.microphoneConnected ? "Connected" : "Not connected")")
            Button("Stop") { model.stopMicrophone() }
                .disabled(!model.microphoneConnected)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

private struct FileTransferView: View {
    @ObservedObject var model: AppModel
    @State private var photoItems: [PhotosPickerItem] = []

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $model.section) {
                ForEach(SidebarSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)

            switch model.section {
            case .nearby:
                deviceList
            case .trusted:
                trustedList
            case .log:
                logList
            }

            if let device = model.selectedDevice, model.section == .nearby {
                sendBar(device)
            }
            transferList
        }
    }

    private var deviceList: some View {
        List {
            if let error = model.startupError {
                Text(error)
                    .foregroundStyle(.red)
            } else if model.devices.isEmpty {
                ContentUnavailableView(
                    "No devices yet",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Computers running Nexus on this network show up here.")
                )
            } else {
                ForEach(model.devices) { device in
                    Button {
                        model.selectedID = device.deviceId
                        model.sendShared(to: device.deviceId)
                    } label: {
                        DeviceRow(device: device)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(model.selectedID == device.deviceId ? Color.accentColor.opacity(0.14) : Color.clear)
                }
            }
        }
        .refreshable { model.refresh() }
    }

    private var trustedList: some View {
        List {
            if model.trusted.isEmpty {
                ContentUnavailableView("No trusted computers", systemImage: "checkmark.shield", description: Text("Accept a pairing request to send files."))
            } else {
                ForEach(model.trusted) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.deviceName)
                        Text(record.platform.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Remove") { model.removeTrusted(record.deviceId) }
                            Button("Block") { model.blockTrusted(record.deviceId) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var logList: some View {
        List {
            if model.logs.isEmpty {
                ContentUnavailableView("No messages yet", systemImage: "list.bullet.rectangle", description: Text("Connection messages will show up here."))
            } else {
                ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                }
            }
        }
    }

    private func sendBar(_ device: NearbyDevice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(device.deviceName)
                .font(.headline)
            if let address = device.addressText {
                Text(address)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text(device.canSendFiles ? "Ready to send." : "This computer is not ready for a file yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if device.canSendFiles {
                HStack(spacing: 8) {
                    Button("Send files") { model.importing = true }
                        .buttonStyle(.borderedProminent)
                    PhotosPicker(
                        selection: $photoItems,
                        matching: .any(of: [.images, .videos]),
                        preferredItemEncoding: .current
                    ) {
                        Text("Photos")
                    }
                    .buttonStyle(.bordered)
                }
                .onChange(of: photoItems) { _, items in
                    guard !items.isEmpty else { return }
                    let chosen = items
                    photoItems = []
                    Task {
                        let urls = await LibraryExport.files(from: chosen)
                        if urls.isEmpty {
                            model.statusMessage = "Those photos could not be opened."
                        } else {
                            model.send(urls: urls)
                        }
                    }
                }
            }
            if let status = model.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private var transferList: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(model.visibleTransfers) { transfer in
                    TransferProgressView(snapshot: transfer, cancel: { model.cancel(transfer.id) }, dismiss: { model.dismiss(transfer.id) })
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .frame(maxHeight: model.visibleTransfers.isEmpty ? 0 : 240)
    }
}

/// Copies a photo or video out of the system picker. The picker file disappears
/// when loading returns, so the bytes have to land in our own temporary folder first.
private enum LibraryExport {
    static func files(from items: [PhotosPickerItem]) async -> [URL] {
        var urls: [URL] = []
        for item in items {
            let movie = item.supportedContentTypes.contains { $0.conforms(to: .movie) || $0.conforms(to: .video) }
            if movie, let file = try? await item.loadTransferable(type: LibraryMovie.self) {
                urls.append(file.url)
            } else if let file = try? await item.loadTransferable(type: LibraryImage.self) {
                urls.append(file.url)
            }
        }
        return urls
    }

    fileprivate static func keep(_ source: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-photos", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? "Photo" : stem
        var destination = directory.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")
        if FileManager.default.fileExists(atPath: destination.path) {
            let suffix = String(UUID().uuidString.prefix(4))
            destination = directory.appendingPathComponent(ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)")
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }
}

private struct LibraryImage: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .image) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            Self(url: try LibraryExport.keep(received.file))
        }
    }
}

private struct LibraryMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            Self(url: try LibraryExport.keep(received.file))
        }
    }
}

private struct ClipboardSyncView: View {
    @ObservedObject var model: AppModel

    private var peers: [NearbyDevice] {
        model.devices.filter { $0.trust == .trusted }
    }

    var body: some View {
        List {
            Section {
                Toggle("Sync clipboard", isOn: $model.clipboardEnabled)
                Button("Paste") { model.pasteClipboard() }
                    .disabled(!model.clipboardEnabled || peers.isEmpty)
            } footer: {
                Text(explanation)
            }
            if let status = model.statusMessage {
                Text(status)
                    .foregroundStyle(.red)
            }
            Section("Recent") {
                if model.clipboardHistory.isEmpty {
                    Text("Nothing copied yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.clipboardHistory) { item in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                if let thumbnail = item.thumbnail {
                                    Image(uiImage: thumbnail)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: 280, maxHeight: 120, alignment: .leading)
                                }
                                Text(item.text ?? "Photo")
                                    .lineLimit(4)
                            }
                            Spacer()
                            Button("Copy") { model.copyClipboardItem(item.id) }
                        }
                    }
                }
            }
        }
    }

    private var explanation: String {
        if !model.clipboardEnabled {
            return "Clipboard sync is off. Copies stay on this iPhone."
        }
        if peers.isEmpty {
            return "Pair a computer in File transfer. Paste then sends the current text or photo."
        }
        if peers.count == 1, let peer = peers.first {
            return "Paste sends the current text or photo to \(peer.deviceName). Nexus does not watch the clipboard while this app is in the background."
        }
        return "Paste sends the current text or photo to every trusted computer. Nexus does not watch the clipboard while this app is in the background."
    }
}

private struct DeviceRow: View {
    let device: NearbyDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.platform == .windows ? "pc" : device.platform == .ios ? "iphone" : "laptopcomputer")
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.deviceName)
                if let address = device.addressText {
                    Text(address)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        var parts = [device.platform.rawValue]
        if device.transports.contains(.localNetwork) { parts.append("LAN") }
        if device.transports.contains(.bluetooth) { parts.append("BLE") }
        parts.append(device.online ? "Online" : "Offline")
        switch device.trust {
        case .trusted: parts.append("Trusted")
        case .blocked: parts.append("Blocked")
        case .unknown: break
        }
        return parts.joined(separator: " · ")
    }
}

private struct TransferProgressView: View {
    let snapshot: TransferSnapshot
    let cancel: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(snapshot.fileName)
                    .font(.headline)
                Spacer()
                if snapshot.phase.isTerminal {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Remove")
                }
            }
            Text(snapshot.peerName)
                .font(.caption)
                .foregroundStyle(.secondary)
            ProgressView(value: snapshot.fraction)
            Text("\(ByteFormat.format(snapshot.bytesDone)) / \(ByteFormat.format(snapshot.bytesTotal)) · \(snapshot.statusText)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !snapshot.phase.isTerminal {
                Button("Cancel", action: cancel)
            }
        }
        .padding(.vertical, 4)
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

private struct IncomingSheet: View {
    let offer: IncomingOffer
    let directory: URL
    let accept: () -> Void
    let decline: () -> Void
    let chooseDirectory: (URL) -> Void
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(offer.peerName) wants to send \(offer.files.first?.filename ?? "a file").")
                    .font(.title3)
                Text("Save to \(directory.lastPathComponent)")
                    .foregroundStyle(.secondary)
                Button("Choose folder") { choosing = true }
                HStack {
                    Button("Decline", role: .destructive, action: decline)
                    Spacer()
                    Button("Accept", action: accept)
                        .buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Incoming file")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    chooseDirectory(url)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

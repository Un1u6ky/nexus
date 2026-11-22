import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct FileTransferView: View {
    @Binding var section: SidebarSection
    var startupError: String?
    var devices: [NearbyDevice]
    @Binding var selectedID: UUID?
    var sendShared: (UUID) -> Void
    var refresh: () -> Void
    var logs: [String]
    var selectedDevice: NearbyDevice?
    var setImporting: () -> Void
    @Binding var statusMessage: String?
    var send: ([URL]) -> Void
    var transfers: [TransferSnapshot]
    var cancel: (UUID) -> Void
    var dismiss: (UUID) -> Void
    @State private var photoItems: [PhotosPickerItem] = []

    var body: some View {
        List {
            Section {
                Picker("Section", selection: $section) {
                    ForEach(SidebarSection.allCases) { section in
                        Text(LocalizedStringKey(section.rawValue)).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            switch section {
            case .nearby:
                deviceSection
                if let device = selectedDevice {
                    sendSection(device)
                }
                if !transfers.isEmpty {
                    Section("Transfers") {
                        ForEach(transfers) { transfer in
                            TransferProgressView(snapshot: transfer, cancel: { cancel(transfer.id) }, dismiss: { dismiss(transfer.id) })
                        }
                    }
                }
            case .log:
                logSection
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { refresh() }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            let chosen = items
            photoItems = []
            Task {
                let urls = await LibraryExport.files(from: chosen)
                if urls.isEmpty {
                    statusMessage = "Those photos could not be opened."
                } else {
                    send(urls)
                }
            }
        }
    }

    private var trustedDevices: [NearbyDevice] {
        devices.filter { $0.trust == .trusted }
    }

    @ViewBuilder
    private var deviceSection: some View {
        if let error = startupError {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        } else if trustedDevices.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("No confirmed devices", systemImage: "antenna.radiowaves.left.and.right")
                        .symbolEffect(.variableColor.iterative.reversing)
                } description: {
                    Text("Confirm a device on the Devices tab. It shows up here when it is nearby.")
                }
            }
        } else {
            Section {
                ForEach(trustedDevices) { device in
                    Button {
                        selectedID = device.deviceId
                        sendShared(device.deviceId)
                    } label: {
                        HStack {
                            DeviceRow(device: device)
                            if selectedID == device.deviceId {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Send to")
            }
        }
    }

    private var logSection: some View {
        Section {
            if logs.isEmpty {
                ContentUnavailableView("No messages yet", systemImage: "list.bullet.rectangle", description: Text("Connection messages will show up here."))
            } else {
                ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                }
            }
        }
    }

    private func sendSection(_ device: NearbyDevice) -> some View {
        Section {
            if device.canSendFiles {
                HStack(spacing: 10) {
                    Button(action: setImporting) {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill")
                                .accessibilityHidden(true)
                            Text("Files")
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(.borderedProminent)
                    PhotosPicker(
                        selection: $photoItems,
                        matching: .any(of: [.images, .videos]),
                        preferredItemEncoding: .current
                    ) {
                        Label("Photos", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            } else {
                Label(device.online ? String(localized: "This computer is not ready for a file yet.") : String(localized: "Offline. Files can be sent when it is back on the network."), systemImage: device.online ? "hourglass" : "wifi.slash")
                    .foregroundStyle(.secondary)
            }
            if let statusMessage {
                Label(statusMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Send to \(device.deviceName)")
        }
    }
}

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
}

private struct LibraryImage: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .image) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            Self(url: try PhotoStaging.keep(received.file))
        }
    }
}

private struct LibraryMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            Self(url: try PhotoStaging.keep(received.file))
        }
    }
}

/// The device icon for a platform. Symbols are resizable so they fill the frame
/// the same way the drawn Linux mark does.
struct PlatformMark: View {
    let platform: DevicePlatform

    init(_ platform: DevicePlatform) {
        self.platform = platform
    }

    var body: some View {
        if let symbol = platformSymbol(platform) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
        } else {
            LinuxComputerMark()
                .fill(style: FillStyle(eoFill: true))
                .aspectRatio(1, contentMode: .fit)
                .accessibilityLabel("Linux")
        }
    }
}

/// Green when the device answers on the network, grey when it is away.
struct StatusDot: View {
    let online: Bool

    var body: some View {
        Circle()
            .fill(online ? Color.green : Color.secondary.opacity(0.6))
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 1.5))
            .accessibilityLabel(online ? String(localized: "Online") : String(localized: "Offline"))
    }
}

private func platformSymbol(_ platform: DevicePlatform) -> String? {
    switch platform {
    case .macos: return "laptopcomputer"
    case .windows: return "pc"
    case .ios: return "iphone"
    case .android: return "smartphone"
    case .linux: return nil
    }
}

struct DeviceRow: View {
    let device: NearbyDevice

    var body: some View {
        HStack(spacing: 12) {
            PlatformMark(device.platform)
                .frame(width: 24, height: 24)
                .foregroundStyle(device.online ? Color.accentColor : Color.secondary)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(online: device.online)
                        .offset(x: 4, y: 4)
                }
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.deviceName)
                    .fontWeight(.medium)
                Text(DeviceLink.summary(device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

enum DeviceLink {
    static func summary(_ device: NearbyDevice) -> String {
        // How the device is reached (LAN, BLE) is on the Devices tab.
        var parts = [device.platform.rawValue]
        parts.append(device.online ? String(localized: "Online") : String(localized: "Offline"))
        switch device.trust {
        case .trusted: parts.append(String(localized: "Trusted"))
        case .blocked: parts.append(String(localized: "Blocked"))
        case .unknown: break
        }
        return parts.joined(separator: " · ")
    }
}

struct TransferProgressView: View {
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
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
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
                Button("Cancel", role: .destructive, action: cancel)
                    .buttonStyle(.borderless)
            }
            if snapshot.canReveal {
                Button("Show in Files", systemImage: "folder") { SavedFiles.reveal(snapshot.savedPaths) }
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }
}

struct IncomingSheet: View {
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

/// Asked once, while no folder was chosen: received files go straight to the Downloads folder of Files when the
/// person picks it. iOS lets an app write there only into a folder the person chose.
struct SaveFolderSheet: View {
    let choose: (URL) -> Void
    let keep: () -> Void
    @State private var choosing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Where should received files go?")
                    .font(.title3)
                Text("Pick Downloads in On My iPhone, and every file you receive shows up there in Files. Without it, files go to the Nexus folder.")
                    .foregroundStyle(.secondary)
                Button("Choose Downloads") { choosing = true }
                    .buttonStyle(.borderedProminent)
                Button("Keep the Nexus folder", action: keep)
                Spacer()
            }
            .padding(24)
            .navigationTitle("Received files")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    choose(url)
                }
            }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
    }
}

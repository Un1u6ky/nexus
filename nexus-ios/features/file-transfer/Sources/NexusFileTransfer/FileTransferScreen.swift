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
    var trusted: [TrustedDeviceRecord]
    var removeTrusted: (UUID) -> Void
    var blockTrusted: (UUID) -> Void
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
        VStack(spacing: 0) {
            Picker("Section", selection: $section) {
                ForEach(SidebarSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)

            switch section {
            case .nearby:
                deviceList
            case .trusted:
                trustedList
            case .log:
                logList
            }

            if let device = selectedDevice, section == .nearby {
                sendBar(device)
            }
            transferList
        }
    }

    private var deviceList: some View {
        List {
            if let error = startupError {
                Text(error)
                    .foregroundStyle(.red)
            } else if devices.isEmpty {
                ContentUnavailableView(
                    "No devices yet",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Computers running Nexus on this network show up here.")
                )
            } else {
                ForEach(devices) { device in
                    Button {
                        selectedID = device.deviceId
                        sendShared(device.deviceId)
                    } label: {
                        DeviceRow(device: device)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(selectedID == device.deviceId ? Color.accentColor.opacity(0.14) : Color.clear)
                }
            }
        }
        .refreshable { refresh() }
    }

    private var trustedList: some View {
        List {
            if trusted.isEmpty {
                ContentUnavailableView("No trusted computers", systemImage: "checkmark.shield", description: Text("Accept a pairing request to send files."))
            } else {
                ForEach(trusted) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.deviceName)
                        Text(record.platform.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Remove") { removeTrusted(record.deviceId) }
                            Button("Block") { blockTrusted(record.deviceId) }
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
            Text(device.canSendFiles ? "Ready to send." : (device.online ? "This computer is not ready for a file yet." : "Offline"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if device.canSendFiles {
                HStack(spacing: 8) {
                    Button("Send files", action: setImporting)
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
                            statusMessage = "Those photos could not be opened."
                        } else {
                            send(urls)
                        }
                    }
                }
            }
            if let statusMessage {
                Text(statusMessage)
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
                ForEach(transfers) { transfer in
                    TransferProgressView(snapshot: transfer, cancel: { cancel(transfer.id) }, dismiss: { dismiss(transfer.id) })
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .frame(maxHeight: transfers.isEmpty ? 0 : 240)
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

struct DeviceRow: View {
    let device: NearbyDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.platform == .windows ? "pc" : device.platform == .ios ? "iphone" : device.platform == .android ? "smartphone" : "laptopcomputer")
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.deviceName)
                if let address = device.addressText {
                    Text(address)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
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

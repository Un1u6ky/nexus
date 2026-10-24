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

@ViewBuilder
private func platformMark(_ platform: DevicePlatform) -> some View {
    if let symbol = platformSymbol(platform) {
        Image(systemName: symbol)
    } else {
        LinuxComputerMark()
            .fill(style: FillStyle(eoFill: true))
            .accessibilityLabel("Linux")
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
        HStack(spacing: 10) {
            platformMark(device.platform)
                .frame(width: 22, height: 22)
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

private struct LinuxComputerMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: point(19.62, 22.07, in: rect))
        path.addLine(to: point(20.46, 22.07, in: rect))
        path.addLine(to: point(21.23, 21.79, in: rect))
        path.addLine(to: point(21.89, 21.15, in: rect))
        path.addLine(to: point(22.28, 20.23, in: rect))
        path.addLine(to: point(22.28, 7.21, in: rect))
        path.addLine(to: point(22.02, 6.51, in: rect))
        path.addLine(to: point(21.54, 5.89, in: rect))
        path.addLine(to: point(21.12, 5.59, in: rect))
        path.addLine(to: point(20.62, 5.40, in: rect))
        path.addLine(to: point(14.73, 5.37, in: rect))
        path.addLine(to: point(14.73, 3.90, in: rect))
        path.addLine(to: point(15.00, 3.87, in: rect))
        path.addLine(to: point(15.31, 3.65, in: rect))
        path.addLine(to: point(15.58, 3.07, in: rect))
        path.addLine(to: point(15.45, 2.36, in: rect))
        path.addLine(to: point(15.21, 2.09, in: rect))
        path.addLine(to: point(14.86, 1.93, in: rect))
        path.addLine(to: point(8.98, 1.96, in: rect))
        path.addLine(to: point(8.53, 2.36, in: rect))
        path.addLine(to: point(8.40, 3.07, in: rect))
        path.addLine(to: point(8.69, 3.68, in: rect))
        path.addLine(to: point(9.24, 3.90, in: rect))
        path.addLine(to: point(9.24, 5.37, in: rect))
        path.addLine(to: point(3.51, 5.37, in: rect))
        path.addLine(to: point(2.69, 5.68, in: rect))
        path.addLine(to: point(2.09, 6.29, in: rect))
        path.addLine(to: point(1.74, 7.00, in: rect))
        path.addLine(to: point(1.64, 7.58, in: rect))
        path.addLine(to: point(1.64, 19.86, in: rect))
        path.addLine(to: point(1.72, 20.32, in: rect))
        path.addLine(to: point(2.06, 21.12, in: rect))
        path.addLine(to: point(2.43, 21.54, in: rect))
        path.addLine(to: point(2.90, 21.88, in: rect))
        path.addLine(to: point(3.51, 22.07, in: rect))
        path.addLine(to: point(19.59, 22.07, in: rect))
        path.closeSubpath()
        path.move(to: point(14.36, 16.33, in: rect))
        path.addLine(to: point(14.63, 15.35, in: rect))
        path.addLine(to: point(14.68, 13.23, in: rect))
        path.addLine(to: point(14.89, 11.36, in: rect))
        path.addLine(to: point(15.10, 10.56, in: rect))
        path.addLine(to: point(15.52, 9.82, in: rect))
        path.addLine(to: point(13.76, 9.82, in: rect))
        path.addLine(to: point(13.25, 11.26, in: rect))
        path.addLine(to: point(13.52, 11.82, in: rect))
        path.addLine(to: point(13.60, 12.31, in: rect))
        path.addLine(to: point(13.41, 12.86, in: rect))
        path.addLine(to: point(13.10, 13.14, in: rect))
        path.addLine(to: point(13.23, 13.72, in: rect))
        path.addLine(to: point(13.20, 14.30, in: rect))
        path.addLine(to: point(13.04, 14.73, in: rect))
        path.addLine(to: point(12.51, 15.16, in: rect))
        path.addLine(to: point(12.09, 15.16, in: rect))
        path.addLine(to: point(11.78, 15.01, in: rect))
        path.addLine(to: point(11.46, 14.52, in: rect))
        path.addLine(to: point(11.38, 13.96, in: rect))
        path.addLine(to: point(10.64, 13.96, in: rect))
        path.addLine(to: point(10.46, 14.70, in: rect))
        path.addLine(to: point(9.98, 15.07, in: rect))
        path.addLine(to: point(9.61, 15.04, in: rect))
        path.addLine(to: point(9.29, 14.76, in: rect))
        path.addLine(to: point(9.14, 14.03, in: rect))
        path.addLine(to: point(9.24, 13.50, in: rect))
        path.addLine(to: point(9.50, 12.98, in: rect))
        path.addLine(to: point(9.19, 12.52, in: rect))
        path.addLine(to: point(9.14, 11.94, in: rect))
        path.addLine(to: point(9.50, 11.20, in: rect))
        path.addLine(to: point(9.50, 10.43, in: rect))
        path.addLine(to: point(9.29, 9.82, in: rect))
        path.addLine(to: point(8.45, 9.82, in: rect))
        path.addLine(to: point(8.77, 10.22, in: rect))
        path.addLine(to: point(8.92, 10.86, in: rect))
        path.addLine(to: point(8.92, 11.91, in: rect))
        path.addLine(to: point(8.69, 14.15, in: rect))
        path.addLine(to: point(8.77, 15.44, in: rect))
        path.addLine(to: point(9.16, 16.73, in: rect))
        path.addLine(to: point(9.72, 17.49, in: rect))
        path.addLine(to: point(10.30, 17.89, in: rect))
        path.addLine(to: point(10.98, 18.11, in: rect))
        path.addLine(to: point(11.88, 18.14, in: rect))
        path.addLine(to: point(12.59, 18.02, in: rect))
        path.addLine(to: point(13.15, 17.80, in: rect))
        path.addLine(to: point(13.70, 17.40, in: rect))
        path.addLine(to: point(14.13, 16.88, in: rect))
        path.addLine(to: point(14.36, 16.36, in: rect))
        path.closeSubpath()
        path.move(to: point(10.67, 11.29, in: rect))
        path.addLine(to: point(10.98, 11.20, in: rect))
        path.addLine(to: point(11.41, 11.26, in: rect))
        path.addLine(to: point(11.91, 11.54, in: rect))
        path.addLine(to: point(12.65, 12.21, in: rect))
        path.addLine(to: point(11.85, 11.79, in: rect))
        path.addLine(to: point(11.17, 11.57, in: rect))
        path.addLine(to: point(10.64, 11.63, in: rect))
        path.addLine(to: point(9.90, 12.00, in: rect))
        path.addLine(to: point(10.22, 11.60, in: rect))
        path.addLine(to: point(10.67, 11.32, in: rect))
        path.closeSubpath()
        path.move(to: point(3.33, 10.99, in: rect))
        path.addLine(to: point(3.33, 7.70, in: rect))
        path.addLine(to: point(3.64, 7.34, in: rect))
        path.addLine(to: point(20.33, 7.34, in: rect))
        path.addLine(to: point(20.65, 7.70, in: rect))
        path.addLine(to: point(20.65, 19.73, in: rect))
        path.addLine(to: point(20.33, 20.10, in: rect))
        path.addLine(to: point(3.56, 20.07, in: rect))
        path.addLine(to: point(3.33, 19.73, in: rect))
        path.addLine(to: point(3.33, 11.02, in: rect))
        path.closeSubpath()
        path.move(to: point(11.78, 13.69, in: rect))
        path.addLine(to: point(11.85, 14.06, in: rect))
        path.addLine(to: point(12.09, 14.24, in: rect))
        path.addLine(to: point(12.38, 14.18, in: rect))
        path.addLine(to: point(12.57, 13.90, in: rect))
        path.addLine(to: point(12.54, 13.29, in: rect))
        path.addLine(to: point(12.28, 12.95, in: rect))
        path.addLine(to: point(12.78, 12.77, in: rect))
        path.addLine(to: point(13.04, 12.34, in: rect))
        path.addLine(to: point(12.96, 12.03, in: rect))
        path.addLine(to: point(12.62, 11.66, in: rect))
        path.addLine(to: point(11.56, 10.86, in: rect))
        path.addLine(to: point(10.96, 10.71, in: rect))
        path.addLine(to: point(10.43, 11.02, in: rect))
        path.addLine(to: point(9.77, 11.75, in: rect))
        path.addLine(to: point(9.66, 12.00, in: rect))
        path.addLine(to: point(9.72, 12.46, in: rect))
        path.addLine(to: point(10.19, 12.92, in: rect))
        path.addLine(to: point(9.74, 13.53, in: rect))
        path.addLine(to: point(9.74, 13.90, in: rect))
        path.addLine(to: point(9.93, 14.21, in: rect))
        path.addLine(to: point(10.17, 14.24, in: rect))
        path.addLine(to: point(10.40, 14.09, in: rect))
        path.addLine(to: point(10.51, 13.23, in: rect))
        path.addLine(to: point(10.88, 13.41, in: rect))
        path.addLine(to: point(11.25, 13.41, in: rect))
        path.addLine(to: point(11.85, 13.17, in: rect))
        path.addLine(to: point(11.78, 13.66, in: rect))
        path.closeSubpath()
        return path
    }

    private func point(_ x: CGFloat, _ y: CGFloat, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + (24 - y) / 24 * rect.height)
    }
}

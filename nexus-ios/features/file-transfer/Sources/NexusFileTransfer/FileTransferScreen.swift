import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct FileTransferView: View {
    var startupError: String?
    var devices: [NearbyDevice]
    @Binding var selectedID: UUID?
    var refresh: () -> Void
    @Binding var statusMessage: String?
    var send: ([URL], UUID) -> Void
    var sendDropped: ([URL], UUID) -> Void
    var transfers: [TransferSnapshot]
    var cancel: (UUID) -> Void
    var dismiss: (UUID) -> Void
    var recent: [TransferRecord]
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var choosingPhotos = false
    @State private var importing = false
    @State private var showingAll = false
    /// What the warning about an unconfirmed device goes on to: the file importer or the photo picker.
    @State private var asking: PendingPick?
    @State private var pickerRecipient: UUID?

    private enum Pick { case files, photos }

    private struct PendingPick: Identifiable {
        let id = UUID()
        let pick: Pick
        let recipient: UUID
        let name: String
    }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                GeometryReader { geometry in
                    if TabletLayout.usesColumns(workspaceWidth: geometry.size.width) {
                        HStack(spacing: 0) {
                            VStack(spacing: 12) {
                                tabletSendPanel
                                tabletDropPanel
                                Spacer(minLength: 0)
                            }
                            .frame(width: min(390, geometry.size.width * 0.44))
                            Divider()
                            List {
                                historyPanel
                            }
                        }
                    } else {
                        VStack(spacing: 12) {
                            tabletSendPanel
                            tabletDropPanel
                            List { historyPanel }
                        }
                    }
                }
            } else {
                singleColumn
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .refreshable { refresh() }
        .photosPicker(isPresented: $choosingPhotos, selection: $photoItems, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, let recipient = pickerRecipient {
                send(urls, recipient)
            }
            pickerRecipient = nil
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty, let recipient = pickerRecipient else { return }
            pickerRecipient = nil
            let chosen = items
            photoItems = []
            Task {
                let urls = await LibraryExport.files(from: chosen)
                if urls.isEmpty {
                    statusMessage = String(localized: "Those photos could not be opened.")
                } else {
                    send(urls, recipient)
                }
            }
        }
        .onAppear(perform: pickFirst)
        .onChange(of: targets.map(\.deviceId)) { _, _ in pickFirst() }
        .alert(String(localized: "Send to an unconfirmed device?"), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { pick in
            Button("Send") { open(pick) }
            Button("Cancel", role: .cancel) {}
        } message: { pick in
            Text("\(pick.name) is not confirmed. Its person is asked to accept the files. Send only to a device you recognize.")
        }
        .sheet(isPresented: $showingAll) {
            NavigationStack {
                List(recent) { RecentTransferRow(record: $0) }
                    .navigationTitle("Recent transfers")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showingAll = false } }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var singleColumn: some View {
        List {
            sendPanel
            historyPanel
        }
    }

    @ViewBuilder
    private var sendPanel: some View {
        deviceSection
        if let device = chosen {
            sendSection(device)
        }
    }

    private var tabletSendPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = startupError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else {
                Text("Send to")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 14)
                if let device = chosen {
                    recipientMenu(device)
                        .padding(16)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    if device.canSendFiles {
                        sendButtons
                    } else {
                        Label(device.online ? String(localized: "This computer is not ready for a file yet.") : String(localized: "Offline. Files can be sent when it is back on the network."), systemImage: device.online ? "hourglass" : "wifi.slash")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView {
                        Label("No device yet", systemImage: "antenna.radiowaves.left.and.right")
                    } description: {
                        Text("Devices with Nexus on this network show up here.")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let statusMessage {
                Label(statusMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // Keep the native drop view outside the scrolling List. Both the wide and compact
    // iPad layouts expose it to UIKit for drags originating in another app.
    @ViewBuilder
    private var tabletDropPanel: some View {
        if let device = chosen, device.trust == .trusted && device.canSendFiles {
            VStack(spacing: 10) {
                NativeFileDropTarget { providers in
                    importDrop(providers, to: device.deviceId)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 90)
                PasteButton(payloadType: DroppedFile.self) { files in
                    sendFileURLs(files.map(\.url), to: device.deviceId)
                }
                .keyboardShortcut("v", modifiers: .command)
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    @discardableResult
    private func sendFileURLs(_ urls: [URL], to recipient: UUID) -> Bool {
        let local = urls.filter(\.isFileURL)
        guard !local.isEmpty,
              devices.contains(where: { $0.deviceId == recipient && $0.trust == .trusted && $0.canSendFiles }) else {
            urls.forEach(SendFileStaging.remove)
            return false
        }
        sendDropped(local, recipient)
        return true
    }

    private func importDrop(_ providers: [NSItemProvider], to recipient: UUID) {
        guard !providers.isEmpty else { return }
        let group = DispatchGroup()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            DroppedFileImporter.load(provider) { url in
                DispatchQueue.main.async {
                    if let url { urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { sendDropped(urls, recipient) }
            if urls.count != providers.count {
                statusMessage = String(localized: "Some dropped files could not be opened.")
            }
        }
    }

    @ViewBuilder
    private var historyPanel: some View {
        if !transfers.isEmpty {
            Section("Transfers") {
                ForEach(transfers) { transfer in
                    TransferProgressView(snapshot: transfer, cancel: { cancel(transfer.id) }, dismiss: { dismiss(transfer.id) })
                }
            }
        }
        Section {
            if recent.isEmpty {
                Text("Files sent and received show up here.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(recent.prefix(TransferHistory.shown)) { RecentTransferRow(record: $0) }
            }
        } header: {
            HStack {
                Text("Recent transfers")
                Spacer()
                if recent.count > TransferHistory.shown {
                    Button { showingAll = true } label: {
                        HStack(spacing: 2) {
                            Text("All")
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .font(.subheadline)
                    .textCase(nil)
                }
            }
        }
    }

    /// Confirmed devices first, then unconfirmed ones on this network: files are the one thing they can take.
    private var targets: [NearbyDevice] {
        let trusted = devices.filter { $0.trust == .trusted }.sorted { $0.online && !$1.online }
        let strangers = devices.filter { $0.trust == .unknown && $0.canSendFiles }
        return trusted + strangers
    }

    private var chosen: NearbyDevice? {
        targets.first { $0.deviceId == selectedID } ?? targets.first
    }

    private func pickFirst() {
        if let first = chosen, first.deviceId != selectedID { selectedID = first.deviceId }
    }

    private func guarded(_ pick: Pick) {
        guard let chosen else { return }
        let pending = PendingPick(pick: pick, recipient: chosen.deviceId, name: chosen.deviceName)
        if chosen.trust == .trusted { open(pending) } else { asking = pending }
    }

    private func open(_ pending: PendingPick) {
        guard devices.contains(where: { $0.deviceId == pending.recipient && $0.canSendFiles }) else { return }
        pickerRecipient = pending.recipient
        switch pending.pick {
        case .files: importing = true
        case .photos: choosingPhotos = true
        }
    }

    @ViewBuilder
    private var deviceSection: some View {
        if let error = startupError {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        } else if let device = chosen {
            Section {
                recipientMenu(device)
            } header: {
                Text("Send to")
            }
        } else {
            Section {
                ContentUnavailableView {
                    Label("No device yet", systemImage: "antenna.radiowaves.left.and.right")
                        .symbolEffect(.variableColor.iterative.reversing)
                } description: {
                    Text("Devices with Nexus on this network show up here.")
                }
            } header: {
                Text("Send to")
            }
        }
    }

    private func recipientMenu(_ device: NearbyDevice) -> some View {
        Menu {
            Picker("Send to", selection: Binding(get: { device.deviceId }, set: { selectedID = $0 })) {
                ForEach(targets) { target in
                    Label {
                        Text(target.deviceName)
                        Text(DeviceLink.summary(target))
                    } icon: {
                        Image(systemName: platformSymbol(target.platform, isTablet: target.isTablet) ?? "desktopcomputer")
                    }
                    .tag(target.deviceId)
                }
            }
        } label: {
            ChosenDeviceCard(device: device)
        }
        .buttonStyle(.plain)
    }

    private var sendButtons: some View {
        HStack(spacing: 10) {
            Button { guarded(.files) } label: {
                // Icon and text drawn side by side: a Label in a list row can show its title only.
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .accessibilityHidden(true)
                    Text("Files")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button { guarded(.photos) } label: {
                // Icon and text drawn side by side: a Label in a list row can show its title only.
                HStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle")
                        .accessibilityHidden(true)
                    Text("Photos")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
    }

    private func sendSection(_ device: NearbyDevice) -> some View {
        Section {
            if device.canSendFiles {
                sendButtons
                // Straight under the device card, on the page itself rather than a card of their own.
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
            } else {
                Label(device.online ? String(localized: "This computer is not ready for a file yet.") : String(localized: "Offline. Files can be sent when it is back on the network."), systemImage: device.online ? "hourglass" : "wifi.slash")
                    .foregroundStyle(.secondary)
            }
            if let statusMessage {
                Label(statusMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }
}

/// The chosen device as a card: its icon on a tile, its name, the dot with Online or Offline, and a chevron.
private struct ChosenDeviceCard: View {
    let device: NearbyDevice

    var body: some View {
        HStack(spacing: 14) {
            PlatformMark(device.platform, isTablet: device.isTablet)
                .frame(width: 30, height: 30)
                .foregroundStyle(.tint)
                .frame(width: 52, height: 52)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(device.deviceName)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Circle()
                        .fill(!device.online ? Color.secondary.opacity(0.6) : device.trust == .trusted ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(presence)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Choose a device"))
    }

    private var presence: String {
        let online = device.online ? String(localized: "Online") : String(localized: "Offline")
        // As on Android: whether it is there, then whether it is trusted.
        return online + " · " + (device.trust == .trusted ? String(localized: "Trusted") : String(localized: "Not confirmed"))
    }
}

/// One finished transfer: a tile for the kind of file, its name, Sent to or Received from, the time, and a check.
struct RecentTransferRow: View {
    let record: TransferRecord

    var body: some View {
        HStack(spacing: 12) {
            KindTile(kind: FileKind(fileName: record.file))
            VStack(alignment: .leading, spacing: 2) {
                Text(record.file)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(record.incoming ? String(localized: "Received from \(record.peer)") : String(localized: "Sent to \(record.peer)"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            // The time and a small check share the right edge, so the name and the device keep the room.
            VStack(alignment: .trailing, spacing: 4) {
                Text(Calendar.current.isDateInToday(record.date) ? record.date.formatted(date: .omitted, time: .shortened) : record.date.formatted(date: .numeric, time: .omitted))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Image(systemName: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
                    .accessibilityLabel("Completed")
            }
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}

/// A rounded coloured tile: PDF, ZIP, or DOC in letters, or a symbol for pictures, video, sound, and other files.
private struct KindTile: View {
    let kind: FileKind

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.gradient)
            if let letters {
                Text(verbatim: letters)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }

    private var letters: String? {
        switch kind {
        case .pdf: return "PDF"
        case .archive: return "ZIP"
        case .document: return "DOC"
        default: return nil
        }
    }

    private var symbol: String {
        switch kind {
        case .image: return "photo"
        case .video: return "play.rectangle.fill"
        case .audio: return "music.note"
        case .app: return "app.badge.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        default: return "doc.fill"
        }
    }

    private var color: Color {
        switch kind {
        case .pdf: return .red
        case .archive: return .orange
        case .document: return .blue
        case .image: return .cyan
        case .video: return .purple
        case .audio: return .pink
        case .app: return .indigo
        case .code: return .teal
        case .other: return .gray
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

/// A dedicated UIKit drop target lives outside the list and stays visible while scrolling.
private struct NativeFileDropTarget: UIViewRepresentable {
    var receive: ([NSItemProvider]) -> Void

    func makeUIView(context: Context) -> Target { Target() }
    func updateUIView(_ view: Target, context: Context) { view.receive = receive }

    final class Target: UIView, UIDropInteractionDelegate {
        var receive: ([NSItemProvider]) -> Void = { _ in }

        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.cornerRadius = 10
            backgroundColor = .tertiarySystemFill
            let label = UILabel()
            label.text = String(localized: "Drop files here")
            label.font = .preferredFont(forTextStyle: .headline)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 2
            label.textAlignment = .center
            let icon = UIImageView(image: UIImage(systemName: "arrow.down.document"))
            icon.tintColor = .label
            icon.contentMode = .scaleAspectFit
            icon.setContentHuggingPriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [icon, label])
            row.spacing = 8
            row.alignment = .center
            row.isUserInteractionEnabled = false
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                row.centerXAnchor.constraint(equalTo: centerXAnchor),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
                row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
                row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
            ])
            addInteraction(UIDropInteraction(delegate: self))
        }

        required init?(coder: NSCoder) { nil }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            session.items.contains { DroppedFileImporter.canLoad($0.itemProvider) }
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: UIDropSession) {
            backgroundColor = tintColor.withAlphaComponent(0.22)
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            UIDropProposal(operation: .copy)
        }

        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            receive(session.items.map(\.itemProvider))
            backgroundColor = .tertiarySystemFill
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
            backgroundColor = .tertiarySystemFill
        }

        func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
            backgroundColor = .tertiarySystemFill
        }
    }
}

/// A paste may expose a temporary URL only while the representation is being imported.
private struct DroppedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(url: try DroppedFileImporter.stage(received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            Self(url: try DroppedFileImporter.stage(received.file))
        }
        FileRepresentation(importedContentType: .item) { received in
            Self(url: try DroppedFileImporter.stage(received.file))
        }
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
    let isTablet: Bool

    init(_ platform: DevicePlatform, isTablet: Bool = false) {
        self.platform = platform
        self.isTablet = isTablet
    }

    var body: some View {
        if let symbol = platformSymbol(platform, isTablet: isTablet) {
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
    /// An online device that still waits for confirmation: orange instead of green.
    var pending = false

    var body: some View {
        Circle()
            .fill(!online ? Color.secondary.opacity(0.6) : pending ? Color.orange : Color.green)
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 1.5))
            .accessibilityLabel(!online ? String(localized: "Offline") : pending ? String(localized: "Waiting for confirmation") : String(localized: "Online"))
    }
}

func platformSymbol(_ platform: DevicePlatform, isTablet: Bool = false) -> String? {
    switch platform {
    case .macos: return "laptopcomputer"
    case .windows: return "pc"
    case .ios: return isTablet ? "ipad" : "iphone"
    case .android: return isTablet ? "ipad.landscape" : "smartphone"
    case .linux: return nil
    }
}

struct DeviceRow: View {
    let device: NearbyDevice

    var body: some View {
        HStack(spacing: 12) {
            PlatformMark(device.platform, isTablet: device.isTablet)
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
        var parts = [device.isIPad ? "iPadOS" : device.platform.rawValue]
        parts.append(device.online ? String(localized: "Online") : String(localized: "Offline"))
        switch device.trust {
        case .trusted: parts.append(String(localized: "Trusted"))
        case .blocked: parts.append(String(localized: "Blocked"))
        case .unknown: parts.append(String(localized: "Not confirmed"))
        }
        return parts.joined(separator: " · ")
    }
}

struct TransferProgressView: View {
    let snapshot: TransferSnapshot
    let cancel: () -> Void
    let dismiss: () -> Void

    private var barColor: Color {
        switch snapshot.phase {
        case .completed: return .green
        case .failed, .rejected: return .red
        case .cancelled: return .gray
        default: return .accentColor
        }
    }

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
                // A stopped transfer must not look as if it still runs.
                .tint(barColor)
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
    /// False for a device that was never confirmed here: files are the one thing it may send, after this question.
    var confirmed = true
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
                if !confirmed {
                    Label("This device is not confirmed. Accept only if you know it.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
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
                Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("Pick Downloads in On My iPad, and every file you receive shows up there in Files. Without it, files go to the Nexus folder.") : LocalizedStringKey("Pick Downloads in On My iPhone, and every file you receive shows up there in Files. Without it, files go to the Nexus folder."))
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

import AppKit
import NexusCore
import SwiftUI
import UniformTypeIdentifiers

public enum DeviceLink {
    public static func line(lan: Bool, direct: Bool = false, online: Bool = true) -> String {
        if !online {
            return String(localized: "Offline")
        }
        if direct { return "Nexus Direct" }
        if lan {
            return String(localized: "On the local network")
        }
        return String(localized: "Nearby via Bluetooth")
    }

    /// The links a device is reached over right now: "LAN", "BLE", both, or none. Wire names, not translated.
    public static func links(_ transports: Set<TransportKind>) -> [String] {
        var parts: [String] = []
        if transports.contains(.direct) { parts.append("Nexus Direct") }
        else if transports.contains(.localNetwork) { parts.append("LAN") }
        if transports.contains(.bluetooth) { parts.append("BLE") }
        return parts
    }

    public static func summary(platform: String, lan: Bool, direct: Bool = false, bluetooth: Bool, online: Bool, capabilities: [String], trust: TrustState) -> String {
        var parts = [platform]
        if direct { parts.append("Nexus Direct") }
        else if lan { parts.append("LAN") }
        if bluetooth { parts.append("BLE") }
        parts.append(online ? String(localized: "Online") : String(localized: "Offline"))
        if !capabilities.isEmpty {
            parts.append(capabilities.joined(separator: ", "))
        }
        switch trust {
        case .trusted: parts.append(String(localized: "Trusted"))
        case .blocked: parts.append(String(localized: "Blocked"))
        case .unknown: break
        }
        return parts.joined(separator: " · ")
    }
}

public struct FileTransferScreen: View {
    var devices: [NearbyDevice]
    @Binding var selectedID: UUID?
    var startupError: String?
    var selected: NearbyDevice?
    var transfers: [TransferSnapshot]
    @Binding var dropTargeted: Bool
    var statusMessage: String?
    var send: () -> Void
    var paste: () -> Void
    var cancel: (UUID) -> Void
    var dismiss: (UUID) -> Void
    var drop: ([URL]) -> Void
    var watchPaste: (Bool) -> Void

    public init(
        devices: [NearbyDevice],
        selectedID: Binding<UUID?>,
        startupError: String?,
        selected: NearbyDevice?,
        transfers: [TransferSnapshot],
        dropTargeted: Binding<Bool>,
        statusMessage: String?,
        send: @escaping () -> Void,
        paste: @escaping () -> Void,
        cancel: @escaping (UUID) -> Void,
        dismiss: @escaping (UUID) -> Void,
        drop: @escaping ([URL]) -> Void,
        watchPaste: @escaping (Bool) -> Void
    ) {
        self.devices = devices
        _selectedID = selectedID
        self.startupError = startupError
        self.selected = selected
        self.transfers = transfers
        _dropTargeted = dropTargeted
        self.statusMessage = statusMessage
        self.send = send
        self.paste = paste
        self.cancel = cancel
        self.dismiss = dismiss
        self.drop = drop
        self.watchPaste = watchPaste
    }

    public var body: some View {
        sendPage
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { watchPaste(true) }
        .onDisappear { watchPaste(false) }
    }

    /// The devices online now that can take files: confirmed ones, and unconfirmed ones nearby with an address.
    private var sendable: [NearbyDevice] {
        devices.filter { $0.online && ($0.trust == .trusted || $0.canSendFiles) }
    }

    @ViewBuilder
    private var sendPage: some View {
        if let startupError {
            ContentUnavailableView("Nexus could not start", systemImage: "exclamationmark.triangle", description: Text(startupError))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sendable.isEmpty {
            ContentUnavailableView {
                Label("No devices nearby", systemImage: "antenna.radiowaves.left.and.right")
                    .waitingEffect()
            } description: {
                Text("Add a device on the Devices page. It shows up here when it is nearby.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if let selected {
                        DeviceDetailView(
                            device: selected,
                            transfers: transfers,
                            dropTargeted: $dropTargeted,
                            statusMessage: statusMessage,
                            send: send,
                            paste: paste,
                            cancel: cancel,
                            dismiss: dismiss,
                            drop: drop
                        )
                    } else {
                        Label("Pick a device in the toolbar.", systemImage: "hand.point.up.left")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }
}

public struct DeviceRow: View {
    let device: NearbyDevice

    public init(device: NearbyDevice) {
        self.device = device
    }

    public var body: some View {
        HStack(spacing: 10) {
            PlatformMark(device.platform, isTablet: device.isTablet)
                .frame(width: 22, height: 22)
                .foregroundStyle(device.online ? Color.accentColor : Color.secondary)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(online: device.online)
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(device.deviceName)
                    .fontWeight(.medium)
                Text(DeviceLink.summary(
                    platform: device.isIPad ? "iPadOS" : device.platform.label,
                    lan: device.transports.contains(.localNetwork),
                    direct: device.transports.contains(.direct),
                    bluetooth: device.transports.contains(.bluetooth),
                    online: device.online,
                    capabilities: device.capabilities.map(\.rawValue),
                    trust: device.trust
                ))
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

/// Green when the device answers on the network, grey when it is away.
public struct StatusDot: View {
    let online: Bool
    /// An online device that still waits for confirmation: orange instead of green, as on the phones.
    let pending: Bool

    public init(online: Bool, pending: Bool = false) {
        self.online = online
        self.pending = pending
    }

    public var body: some View {
        Circle()
            .fill(!online ? Color.secondary.opacity(0.6) : pending ? Color.orange : Color.green)
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
            .accessibilityLabel(!online ? String(localized: "Offline") : pending ? String(localized: "Waiting for confirmation") : String(localized: "Online"))
    }
}

public struct DeviceDetailView: View {
    let device: NearbyDevice
    let transfers: [TransferSnapshot]
    @Binding var dropTargeted: Bool
    let statusMessage: String?
    let send: () -> Void
    let paste: () -> Void
    let cancel: (UUID) -> Void
    let dismiss: (UUID) -> Void
    let drop: ([URL]) -> Void

    public init(
        device: NearbyDevice,
        transfers: [TransferSnapshot],
        dropTargeted: Binding<Bool>,
        statusMessage: String?,
        send: @escaping () -> Void,
        paste: @escaping () -> Void,
        cancel: @escaping (UUID) -> Void,
        dismiss: @escaping (UUID) -> Void,
        drop: @escaping ([URL]) -> Void
    ) {
        self.device = device
        self.transfers = transfers
        _dropTargeted = dropTargeted
        self.statusMessage = statusMessage
        self.send = send
        self.paste = paste
        self.cancel = cancel
        self.dismiss = dismiss
        self.drop = drop
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Send to \(device.deviceName)")
                        .font(.title2.bold())
                    HStack(spacing: 6) {
                        StatusDot(online: device.online)
                        Text(DeviceLink.line(
                            lan: device.transports.contains(.localNetwork),
                            direct: device.transports.contains(.direct),
                            online: device.online
                        ))
                    }
                    .foregroundStyle(.secondary)
                }
            }
            if device.canSendFiles {
                dropZone
                HStack {
                    Button("Send Files…", systemImage: "square.and.arrow.up", action: send)
                        .keyboardShortcut("o", modifiers: .command)
                        .buttonStyle(.borderedProminent)
                    Button("Paste", systemImage: "doc.on.clipboard", action: paste)
                        .help("Sends the files copied in Finder")
                }
                .controlSize(.large)
            } else if !device.online {
                Text("Files can be sent when \(device.deviceName) is back on the network.")
                    .foregroundStyle(.secondary)
            } else if device.trust == .blocked {
                Text("This device is blocked.")
            } else {
                Text("Nexus can see this computer over Bluetooth, but it has not shared an address yet.")
                    .foregroundStyle(.secondary)
            }
            if let statusMessage {
                StatusBanner(statusMessage)
            }
            ForEach(transfers) { transfer in
                TransferProgressView(snapshot: transfer, cancel: { cancel(transfer.id) }, dismiss: { dismiss(transfer.id) })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
            .background(
                (dropTargeted ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03)),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .frame(height: 160)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary)
                    Text("Drop files here or press ⌘V")
                        .font(.headline)
                    Text("They go to \(device.deviceName) right away.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.secondary)
            }
            .animation(.easeOut(duration: 0.15), value: dropTargeted)
            .onDrop(of: [.fileURL, .folder], isTargeted: $dropTargeted) { providers in
                load(providers)
            }
    }

    private func load(_ providers: [NSItemProvider]) -> Bool {
        loadDroppedFiles(providers, deliver: drop)
    }
}

/// Reads file URLs out of a drop and hands each one over on the main queue.
func loadDroppedFiles(_ providers: [NSItemProvider], deliver: @escaping ([URL]) -> Void) -> Bool {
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
                    deliver([url])
                }
            }
        }
    }
    return accepted
}

public struct TransferProgressView: View {
    let snapshot: TransferSnapshot
    let cancel: () -> Void
    let dismiss: () -> Void

    public init(snapshot: TransferSnapshot, cancel: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.snapshot = snapshot
        self.cancel = cancel
        self.dismiss = dismiss
    }

    public var body: some View {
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
                    Text("· \(TransferProgressText.eta(eta))")
                }
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if !snapshot.phase.isTerminal {
                Button("Cancel", action: cancel)
                    .buttonStyle(.bordered)
            }
            if snapshot.canReveal {
                Button("Show in Finder") { SavedFiles.reveal(snapshot.savedPaths) }
                    .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

public struct IncomingSheet: View {
    let offer: IncomingOffer
    let directory: URL
    let accept: () -> Void
    let decline: () -> Void
    let chooseFolder: () -> Void

    public init(offer: IncomingOffer, directory: URL, accept: @escaping () -> Void, decline: @escaping () -> Void, chooseFolder: @escaping () -> Void) {
        self.offer = offer
        self.directory = directory
        self.accept = accept
        self.decline = decline
        self.chooseFolder = chooseFolder
    }

    public var body: some View {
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

/// Events from discovery, pairing, and transfers. It opens from Settings › Log.
public struct DebugLogView: View {
    @Binding var verbose: Bool
    var logs: [String]

    public init(verbose: Binding<Bool>, logs: [String]) {
        _verbose = verbose
        self.logs = logs
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Verbose", isOn: $verbose)
                .padding(.horizontal, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if logs.isEmpty {
                            Text("Events from discovery, pairing, and transfers show up here.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(Array(logs.enumerated()), id: \.offset) { index, line in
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
                .onChange(of: logs.count) { _, _ in
                    if let last = logs.indices.last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }
        }
    }
}

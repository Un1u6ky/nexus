import AppKit
import NexusCore
import SwiftUI
import UniformTypeIdentifiers

public enum SidebarSection: String, CaseIterable, Identifiable {
    case nearby = "Send"
    case log = "Log"

    public var id: String { rawValue }
}

public enum DeviceLink {
    public static func line(lan: Bool, online: Bool = true) -> String {
        if !online {
            return String(localized: "Offline")
        }
        if lan {
            return String(localized: "On the local network")
        }
        return String(localized: "Nearby via Bluetooth")
    }

    /// The links a device is reached over right now: "LAN", "BLE", both, or none. Wire names, not translated.
    public static func links(_ transports: Set<TransportKind>) -> [String] {
        var parts: [String] = []
        if transports.contains(.localNetwork) { parts.append("LAN") }
        if transports.contains(.bluetooth) { parts.append("BLE") }
        return parts
    }

    public static func summary(platform: String, lan: Bool, bluetooth: Bool, online: Bool, capabilities: [String], trust: TrustState) -> String {
        var parts = [platform]
        if lan { parts.append("LAN") }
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
    @Binding var section: SidebarSection
    var devices: [NearbyDevice]
    @Binding var selectedID: UUID?
    var logs: [String]
    @Binding var verbose: Bool
    var startupError: String?
    var selected: NearbyDevice?
    var transfers: [TransferSnapshot]
    @Binding var dropTargeted: Bool
    var statusMessage: String?
    var refresh: () -> Void
    var send: () -> Void
    var paste: () -> Void
    var cancel: (UUID) -> Void
    var dismiss: (UUID) -> Void
    var drop: ([URL]) -> Void
    var watchPaste: (Bool) -> Void

    public init(
        section: Binding<SidebarSection>,
        devices: [NearbyDevice],
        selectedID: Binding<UUID?>,
        logs: [String],
        verbose: Binding<Bool>,
        startupError: String?,
        selected: NearbyDevice?,
        transfers: [TransferSnapshot],
        dropTargeted: Binding<Bool>,
        statusMessage: String?,
        refresh: @escaping () -> Void,
        send: @escaping () -> Void,
        paste: @escaping () -> Void,
        cancel: @escaping (UUID) -> Void,
        dismiss: @escaping (UUID) -> Void,
        drop: @escaping ([URL]) -> Void,
        watchPaste: @escaping (Bool) -> Void
    ) {
        _section = section
        self.devices = devices
        _selectedID = selectedID
        self.logs = logs
        _verbose = verbose
        self.startupError = startupError
        self.selected = selected
        self.transfers = transfers
        _dropTargeted = dropTargeted
        self.statusMessage = statusMessage
        self.refresh = refresh
        self.send = send
        self.paste = paste
        self.cancel = cancel
        self.dismiss = dismiss
        self.drop = drop
        self.watchPaste = watchPaste
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Send and Log sit on the page, not in the toolbar: next to Settings and
            // Refresh there the hover highlights ran into each other.
            Picker("Section", selection: $section) {
                ForEach(SidebarSection.allCases) { section in
                    Text(LocalizedStringKey(section.rawValue)).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 14)
            .padding(.bottom, 2)
            Group {
                switch section {
                case .nearby:
                    sendPage
                case .log:
                    DebugLogView(verbose: $verbose, logs: logs)
                        .padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                    .help("Look for devices again")
            }
        }
        .onAppear { watchPaste(true) }
        .onDisappear { watchPaste(false) }
    }

    private var sendable: [NearbyDevice] {
        devices.filter { $0.trust == .trusted }
    }

    @ViewBuilder
    private var sendPage: some View {
        if let startupError {
            ContentUnavailableView("Nexus could not start", systemImage: "exclamationmark.triangle", description: Text(startupError))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sendable.isEmpty {
            ContentUnavailableView {
                Label("No confirmed devices", systemImage: "antenna.radiowaves.left.and.right")
                    .symbolEffect(.variableColor.iterative.reversing)
            } description: {
                Text("Confirm a device on the Confirm devices page. It shows up here when it is nearby.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 170), spacing: 16)], alignment: .leading, spacing: 16) {
                        ForEach(sendable) { device in
                            DeviceTile(
                                device: device,
                                selected: device.deviceId == selectedID,
                                select: { selectedID = device.deviceId },
                                drop: { urls in
                                    selectedID = device.deviceId
                                    drop(urls)
                                }
                            )
                        }
                    }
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
                        Label("Select a device, or drop files straight on it.", systemImage: "hand.point.up.left")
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

/// A device as a large tile, as in AirDrop. Files dropped on it go to that device.
struct DeviceTile: View {
    let device: NearbyDevice
    let selected: Bool
    let select: () -> Void
    let drop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        let lit = selected || targeted
        Button(action: select) {
            VStack(spacing: 10) {
                Circle()
                    .fill(device.online ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.gray.opacity(0.5).gradient))
                    .frame(width: 64, height: 64)
                    .overlay {
                        PlatformMark(device.platform)
                            .frame(width: 28, height: 28)
                            .foregroundStyle(.white)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        StatusDot(online: device.online)
                            .scaleEffect(1.5)
                            .offset(x: -4, y: -4)
                    }
                    .shadow(color: device.online ? Color.accentColor.opacity(0.35) : .clear, radius: 8, y: 3)
                VStack(spacing: 2) {
                    Text(device.deviceName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(device.online ? device.platform.label : String(localized: "Offline"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .background(
                lit ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(lit ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .scaleEffect(targeted ? 1.05 : 1)
        .animation(.spring(duration: 0.25), value: targeted)
        .onDrop(of: [.fileURL, .folder], isTargeted: $targeted) { providers in
            guard device.canSendFiles else { return false }
            return loadDroppedFiles(providers, deliver: drop)
        }
        .help(device.canSendFiles ? String(localized: "Drop files to send them to \(device.deviceName)") : device.deviceName)
    }
}

public struct DeviceRow: View {
    let device: NearbyDevice

    public init(device: NearbyDevice) {
        self.device = device
    }

    public var body: some View {
        HStack(spacing: 10) {
            PlatformMark(device.platform)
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
                    platform: device.platform.label,
                    lan: device.transports.contains(.localNetwork),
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

    public init(online: Bool) {
        self.online = online
    }

    public var body: some View {
        Circle()
            .fill(online ? Color.green : Color.secondary.opacity(0.6))
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
            .accessibilityLabel(online ? String(localized: "Online") : String(localized: "Offline"))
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
                    Text("Drop files or a folder")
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

struct DebugLogView: View {
    @Binding var verbose: Bool
    var logs: [String]

    var body: some View {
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

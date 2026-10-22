import AppKit
import NexusCore
import SwiftUI
import UniformTypeIdentifiers

public enum SidebarSection: String, CaseIterable, Identifiable {
    case nearby = "Nearby"
    case trusted = "Trusted"
    case log = "Log"

    public var id: String { rawValue }
}

public enum DeviceLink {
    public static func line(lan: Bool, host: String?, port: UInt16?, online: Bool = true) -> String {
        if !online {
            return "Offline"
        }
        if lan {
            if let host, let port, !host.isEmpty, port != 0 {
                return "On the local network · \(host):\(port)"
            }
            return "On the local network"
        }
        return "Nearby via Bluetooth"
    }

    public static func summary(platform: String, lan: Bool, bluetooth: Bool, online: Bool, capabilities: [String], trust: TrustState) -> String {
        var parts = [platform]
        if lan { parts.append("LAN") }
        if bluetooth { parts.append("BLE") }
        parts.append(online ? "Online" : "Offline")
        if !capabilities.isEmpty {
            parts.append(capabilities.joined(separator: ", "))
        }
        switch trust {
        case .trusted: parts.append("Trusted")
        case .blocked: parts.append("Blocked")
        case .unknown: break
        }
        return parts.joined(separator: " · ")
    }
}

public struct FileTransferScreen: View {
    @Binding var section: SidebarSection
    var devices: [NearbyDevice]
    @Binding var selectedID: UUID?
    var trusted: [TrustedDeviceRecord]
    var logs: [String]
    @Binding var verbose: Bool
    @Binding var nameDraft: String
    var rename: (String) -> Void
    var startupError: String?
    var selected: NearbyDevice?
    var transfers: [TransferSnapshot]
    @Binding var dropTargeted: Bool
    var statusMessage: String?
    var refresh: () -> Void
    var removeTrusted: (UUID) -> Void
    var blockTrusted: (UUID) -> Void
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
        trusted: [TrustedDeviceRecord],
        logs: [String],
        verbose: Binding<Bool>,
        nameDraft: Binding<String>,
        rename: @escaping (String) -> Void,
        startupError: String?,
        selected: NearbyDevice?,
        transfers: [TransferSnapshot],
        dropTargeted: Binding<Bool>,
        statusMessage: String?,
        refresh: @escaping () -> Void,
        removeTrusted: @escaping (UUID) -> Void,
        blockTrusted: @escaping (UUID) -> Void,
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
        self.trusted = trusted
        self.logs = logs
        _verbose = verbose
        _nameDraft = nameDraft
        self.rename = rename
        self.startupError = startupError
        self.selected = selected
        self.transfers = transfers
        _dropTargeted = dropTargeted
        self.statusMessage = statusMessage
        self.refresh = refresh
        self.removeTrusted = removeTrusted
        self.blockTrusted = blockTrusted
        self.send = send
        self.paste = paste
        self.cancel = cancel
        self.dismiss = dismiss
        self.drop = drop
        self.watchPaste = watchPaste
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 300)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { watchPaste(true) }
        .onDisappear { watchPaste(false) }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $section) {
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
                Button("Refresh", action: refresh)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            Group {
                switch section {
                case .nearby:
                    deviceList
                case .trusted:
                    TrustedDevicesView(records: trusted, remove: removeTrusted, block: blockTrusted)
                case .log:
                    DebugLogView(verbose: $verbose, logs: logs)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            thisMac
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var deviceList: some View {
        List(selection: $selectedID) {
            if devices.isEmpty {
                ContentUnavailableView(
                    "No devices yet",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("Computers running Nexus on this network show up here.")
                )
            } else {
                ForEach(devices) { device in
                    Button {
                        selectedID = device.deviceId
                    } label: {
                        DeviceRow(device: device)
                    }
                    .buttonStyle(.plain)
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
            TextField("Name", text: $nameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { rename(nameDraft) }
            Button("Save name") { rename(nameDraft) }
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
    }

    @ViewBuilder
    private var detail: some View {
        if let startupError {
            ContentUnavailableView("Nexus could not start", systemImage: "exclamationmark.triangle", description: Text(startupError))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let selected {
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
            ContentUnavailableView("Nexus", systemImage: "laptopcomputer", description: Text("Select a computer to send files."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            Image(systemName: device.platform.symbol)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.deviceName)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(device.deviceName)
                        .font(.largeTitle.bold())
                    Text(DeviceLink.line(
                        lan: device.transports.contains(.localNetwork),
                        host: device.lanService?.host,
                        port: device.lanService?.port,
                        online: device.online
                    ))
                        .foregroundStyle(.secondary)
                }
                if device.canSendFiles {
                    dropZone
                    HStack {
                        Button("Send files", action: send)
                            .keyboardShortcut("o", modifiers: .command)
                        Button("Paste", action: paste)
                    }
                } else if !device.online {
                    Text("Offline")
                        .foregroundStyle(.secondary)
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
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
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

struct TrustedDevicesView: View {
    var records: [TrustedDeviceRecord]
    var remove: (UUID) -> Void
    var block: (UUID) -> Void

    var body: some View {
        List(records) { record in
            VStack(alignment: .leading, spacing: 6) {
                Text(record.deviceName)
                Text("\(record.platform.label) · \(record.state.rawValue) · \(record.publicKeyFingerprint.prefix(4).map { String(format: "%02x", $0) }.joined())")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Remove") { remove(record.deviceId) }
                    Button("Block") { block(record.deviceId) }
                        .disabled(record.state == .blocked)
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        }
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

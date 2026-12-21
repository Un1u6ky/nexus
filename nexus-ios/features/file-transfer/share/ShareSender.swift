import SwiftUI

/// The Share extension is its own process. It uses the app-group identity and an
/// outgoing-only core, just as the sound broadcast extension does.
@MainActor
final class ShareSender: ObservableObject {
    @Published private(set) var items: [URL]
    @Published private(set) var peers: [SharedPeer] = []
    let links: Bool
    @Published private(set) var sending = false
    @Published private(set) var stopping = false
    @Published private(set) var progress: NexusTransfer?
    @Published private(set) var message: String?
    @Published private(set) var finished = false

    private let batch: URL?
    private var lease: SharedVideos.Lease?
    private let close: () -> Void
    private var client: NexusClient?
    private var browser: LanBrowser?
    private var operation: Task<Void, Never>?
    private var localName = "Nexus"
    private let container: URL

    init(batch: URL, lease: SharedVideos.Lease, close: @escaping () -> Void) {
        self.batch = batch
        self.lease = lease
        self.close = close
        container = batch.deletingLastPathComponent().deletingLastPathComponent()
        items = SharedVideos.files(in: batch)
        links = false
        start()
    }

    init(links: [URL], container: URL, close: @escaping () -> Void) {
        batch = nil
        self.container = container
        self.close = close
        items = links
        self.links = true
        start()
    }

    private func start() {
        guard let group = PhoneSoundShare.group, let data = PhoneSoundShare.dataDirectory,
              FileManager.default.fileExists(atPath: data.appendingPathComponent("identity.json").path) else {
            message = Self.text("Open Nexus once before sending from the Share sheet.")
            return
        }
        NexusClient.setKeychainGroup(group)
        do {
            let client = try NexusClient(
                dataDirectory: data,
                deviceName: PhoneSoundShare.deviceName ?? "iPhone",
                saveDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("nexus-share")
            )
            try client.setCapabilities("file-transfer,handoff")
            let identity = try client.identity()
            localName = identity.name
            client.onEvent = { [weak self] event in
                guard case .transferProgress(let progress) = event else { return }
                Task { @MainActor in
                    guard let self, self.sending else { return }
                    if self.stopping { self.client?.cancelTransfer() }
                    self.progress = progress
                }
            }
            client.listen()
            self.client = client
            let browser = LanBrowser(selfId: identity.id)
            browser.onPeer = { [weak client] id, name, platform, fingerprint, hosts, port in
                try? client?.noteNearbyAt(id: id, name: name, platform: platform, fingerprint: fingerprint,
                                          hosts: hosts, listenPort: port, source: .lan)
            }
            self.browser = browser
            browser.start()
            refresh()
        } catch {
            message = Self.text("The transfer could not be completed.")
        }
    }

    deinit {
        browser?.stop()
    }

    func refresh() {
        guard let client else { return }
        let confirmed = Set(((try? client.trusted()) ?? []).filter { $0.state == .trusted }.map(\.id))
        // Use confirmed endpoints known by the main app even when the share process's
        // Bonjour browser returns nothing. Authentication still happens in the Rust session.
        let live = ((try? client.devices()) ?? []).filter {
            $0.trust == .trusted && $0.online && $0.lan && !$0.host.isEmpty && $0.port != 0
        }.map {
            SharedPeer(id: $0.id, name: $0.name, platform: $0.platform, host: $0.host,
                       port: $0.port, capabilities: $0.capabilities)
        }
        let available = SharedPeerCache.recipients(cached: SharedPeerCache.load(in: container),
                                                  live: live, trusted: confirmed,
                                                  capability: links ? "handoff" : "file-transfer")
        if peers != available { peers = available }
    }

    func send(to peer: SharedPeer) {
        guard !sending, !items.isEmpty, let client, peers.contains(where: { $0.id == peer.id }) else { return }
        message = nil
        sending = true
        let pending = items
        let container = container
        let name = localName
        let links = links
        operation = Task { [weak self] in
            guard let self else { return }
            for item in pending {
                guard !Task.isCancelled else { break }
                self.progress = nil
                do {
                    let transfer = Task.detached {
                        try Task.checkCancellation()
                        // Re-seed the selected LAN endpoint; the expected UUID is verified during TLS.
                        try client.noteNearbyAt(id: peer.id, name: peer.name, platform: peer.platform,
                                                fingerprint: "", hosts: peer.host, listenPort: peer.port, source: .lan)
                        if links {
                            let id = try client.connectDevice(peer.id)
                            guard let json = FeatureWire.encode(HandoffOpen(url: item.absoluteString)) else {
                                throw CocoaError(.fileWriteUnknown)
                            }
                            try client.writeHandoff(json, to: id)
                        } else {
                            _ = try client.sendFile(path: item.path, to: peer.id)
                        }
                    }
                    try await withTaskCancellationHandler {
                        try await transfer.value
                    } onCancel: {
                        transfer.cancel()
                        client.cancelTransfer()
                    }
                    if links {
                        let record = HandoffRecord(peerName: peer.name, incoming: false, shown: item.absoluteString)
                        try? SharedLinks.recordSent(record, in: container)
                    } else {
                        let record = TransferRecord(id: UUID(), file: item.lastPathComponent, from: name,
                                                    to: peer.name, date: Date(), incoming: false)
                        try? SharedVideos.recordSent(record, in: container)
                        SharedVideos.remove(item)
                    }
                    self.items.removeAll { $0 == item }
                } catch {
                    if !Task.isCancelled { self.message = Self.text(links ? "The link could not be sent. Try again." : "The transfer could not be completed.") }
                    break
                }
            }
            self.progress = nil
            self.sending = false
            self.stopping = false
            self.operation = nil
            if self.items.isEmpty {
                self.finished = true
                self.browser?.stop()
                self.lease = nil
            }
        }
    }

    func stopSending() {
        guard sending else { return }
        stopping = true
        operation?.cancel()
        client?.cancelTransfer()
    }

    func sendLater() {
        guard !sending, !items.isEmpty else { return }
        do {
            if let batch {
                try SharedVideos.publish(batch)
            } else {
                for link in items {
                    try SharedLinks.save(link, in: container)
                }
            }
            browser?.stop()
            lease = nil
            close()
        } catch {
            message = Self.text(links ? "Nexus could not import the shared link." : "Nexus could not import the shared files.")
        }
    }

    func cancel() {
        guard !sending else { return }
        if let batch { try? FileManager.default.removeItem(at: batch) }
        browser?.stop()
        lease = nil
        close()
    }

    static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: ShareViewController.strings)
    }
}

struct ShareSenderView: View {
    @ObservedObject var model: ShareSender

    var body: some View {
        NavigationStack {
            Group {
                if model.finished {
                    ContentUnavailableView {
                        Label(ShareSender.text(model.links ? "Link sent." : "Transfer completed."), systemImage: "checkmark.circle")
                    }
                } else if model.sending {
                    VStack(spacing: 16) {
                        if let transfer = model.progress, transfer.bytesTotal > 0 {
                            ProgressView(value: Double(transfer.bytesDone), total: Double(transfer.bytesTotal))
                            Text(transfer.fileName).lineLimit(2)
                        } else {
                            ProgressView()
                        }
                        Text(ShareSender.text("Sending"))
                        Button(ShareSender.text("Cancel"), role: .cancel) { model.stopSending() }
                            .disabled(model.stopping)
                    }
                    .padding()
                } else {
                    List {
                        Section {
                            ForEach(model.items, id: \.self) { item in
                                Label(model.links ? item.absoluteString : item.lastPathComponent,
                                      systemImage: model.links ? "link" : "doc")
                            }
                        }
                        Section {
                            if model.peers.isEmpty {
                                Label(ShareSender.text("No trusted device is nearby."), systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(model.peers) { peer in
                                Button { model.send(to: peer) } label: {
                                    Label(peer.name, systemImage: ["ios", "android"].contains(peer.platform) ? "iphone" : "desktopcomputer")
                                }
                            }
                        }
                        if let message = model.message { Text(message).foregroundStyle(.red) }
                        Button(ShareSender.text("Send later in Nexus")) { model.sendLater() }
                    }
                }
            }
            .navigationTitle(ShareSender.text("Send to"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !model.sending {
                        Button(ShareSender.text(model.finished ? "Done" : "Cancel")) { model.cancel() }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                model.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

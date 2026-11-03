import AppKit
import SwiftUI

public struct ClipboardPeer: Identifiable, Equatable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public struct ClipboardSyncView: View {
    var peers: [ClipboardPeer]
    @Binding var enabled: Bool
    var history: [ClipboardHistoryItem]
    var status: String?
    var refresh: () -> Void
    var copy: (UUID) -> Void
    var appear: () -> Void

    public init(
        peers: [ClipboardPeer],
        enabled: Binding<Bool>,
        history: [ClipboardHistoryItem],
        status: String?,
        refresh: @escaping () -> Void,
        copy: @escaping (UUID) -> Void,
        appear: @escaping () -> Void
    ) {
        self.peers = peers
        _enabled = enabled
        self.history = history
        self.status = status
        self.refresh = refresh
        self.copy = copy
        self.appear = appear
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("Refresh", action: refresh)
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                List {
                    if peers.isEmpty {
                        ContentUnavailableView(
                            "No trusted computers",
                            systemImage: "doc.on.clipboard",
                            description: Text("Confirm a device on the Confirm devices page. It shows up here.")
                        )
                    } else {
                        ForEach(peers) { device in
                            Text(device.name)
                        }
                    }
                }
            }
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                Toggle("Sync clipboard", isOn: $enabled)
                    .toggleStyle(.switch)
                Text(ClipboardCopy.explanation(enabled: enabled, peerNames: peers.map(\.name)))
                    .foregroundStyle(.secondary)
                if history.isEmpty {
                    if enabled, !peers.isEmpty {
                        Text("Nothing copied yet.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(history) { item in
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    if let thumbnail = item.thumbnail {
                                        Image(nsImage: thumbnail)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(maxWidth: 280, maxHeight: 120, alignment: .leading)
                                    }
                                    Text(item.text ?? "Photo")
                                        .lineLimit(4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Button("Copy") { copy(item.id) }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let status, !status.isEmpty {
                    Text(status)
                        .foregroundStyle(.red)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear(perform: appear)
    }
}

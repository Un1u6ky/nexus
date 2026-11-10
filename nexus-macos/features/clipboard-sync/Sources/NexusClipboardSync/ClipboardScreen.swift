import NexusCore
import AppKit
import SwiftUI

public struct ClipboardPeer: Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var platform: DevicePlatform

    public init(id: UUID, name: String, platform: DevicePlatform = .macos) {
        self.id = id
        self.name = name
        self.platform = platform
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
    @State private var query = ""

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
        Form {
            Section {
                Toggle("Sync clipboard", isOn: $enabled)
            } footer: {
                Text(ClipboardCopy.explanation(enabled: enabled, peerNames: peers.map(\.name)))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let status, !status.isEmpty {
                Section {
                    StatusBanner(status)
                }
            }
            Section("Synced with") {
                if peers.isEmpty {
                    Label("Confirm a device on the Confirm devices page. It shows up here.", systemImage: "checkmark.shield")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(peers) { device in
                        HStack {
                            Label {
                                Text(device.name)
                            } icon: {
                                PlatformMark(device.platform)
                                    .frame(width: 18, height: 18)
                                    .foregroundStyle(.tint)
                            }
                            Spacer()
                            if enabled {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .foregroundStyle(.teal)
                                    .help("Syncing")
                            }
                        }
                    }
                }
            }
            Section {
                if shownHistory.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: query.isEmpty ? "doc.on.clipboard" : "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(emptyHistoryText)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(shownHistory) { item in
                        HStack(alignment: .center, spacing: 12) {
                            if let thumbnail = item.thumbnail {
                                Image(nsImage: thumbnail)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            } else {
                                Image(systemName: "text.quote")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                            }
                            Text(item.text ?? String(localized: "Photo"))
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Copy", systemImage: "doc.on.doc") { copy(item.id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Copy again")
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                // The search sits here and not in the toolbar: a toolbar search field kept the window laying
                // itself out about twice a second, and every pass left a tracking record behind in SwiftUI.
                HStack(spacing: 12) {
                    Text("History")
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Search history", text: $query)
                            .textFieldStyle(.plain)
                            .font(.body)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(width: 220)
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
            }
        }
        .onAppear(perform: appear)
    }

    private var shownHistory: [ClipboardHistoryItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return history }
        return history.filter { ($0.text ?? String(localized: "Photo")).localizedCaseInsensitiveContains(text) }
    }

    private var emptyHistoryText: String {
        if !query.isEmpty { return String(localized: "Nothing matches “\(query)”.") }
        if enabled && !peers.isEmpty { return String(localized: "Nothing copied yet.") }
        return String(localized: "Copied text and photos show up here.")
    }
}

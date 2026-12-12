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
    var copy: (UUID) -> Void
    var delete: (UUID) -> Void
    var clear: () -> Void
    var appear: () -> Void
    @State private var query = ""

    public init(
        peers: [ClipboardPeer],
        enabled: Binding<Bool>,
        history: [ClipboardHistoryItem],
        status: String?,
        copy: @escaping (UUID) -> Void,
        delete: @escaping (UUID) -> Void,
        clear: @escaping () -> Void,
        appear: @escaping () -> Void
    ) {
        self.peers = peers
        _enabled = enabled
        self.history = history
        self.status = status
        self.copy = copy
        self.delete = delete
        self.clear = clear
        self.appear = appear
    }

    /// One line under the switch: who the clipboard goes to, or why it goes nowhere.
    private var summary: String {
        guard enabled, !peers.isEmpty else {
            return ClipboardCopy.explanation(enabled: enabled, peerNames: peers.map(\.name))
        }
        return String(localized: "Syncs with \(ListFormatter.localizedString(byJoining: peers.map(\.name)))")
    }

    public var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    Text("Sync clipboard")
                    Text(summary)
                }
            }
            if let status, !status.isEmpty {
                Section {
                    StatusBanner(status)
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
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.text ?? String(localized: "Photo"))
                                    .lineLimit(3)
                                HStack(spacing: 6) {
                                    if let source = item.source { Text(source).lineLimit(1) }
                                    if let time = item.time {
                                        Text(time.formatted(date: .abbreviated, time: .shortened))
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Copy", systemImage: "doc.on.doc") { copy(item.id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Copy again")
                            Button(role: .destructive) { delete(item.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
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
                    Button("Clear all", role: .destructive, action: clear)
                        .disabled(history.isEmpty)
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

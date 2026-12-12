import SwiftUI

struct ClipboardSyncView: View {
    var peerNames: [String]
    @Binding var enabled: Bool
    var status: String?
    var history: [ClipboardHistoryItem]
    var paste: () -> Void
    var copy: (UUID) -> Void
    var delete: (UUID) -> Void
    var clear: () -> Void

    var body: some View {
        List {
            Section {
                // The computers that get the clipboard right now, as on Android.
                Toggle(isOn: $enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync clipboard")
                        Text(peerNames.isEmpty ? String(localized: "No trusted computer is on this network.") : peerNames.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    paste()
                } label: {
                    Text("Paste")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!enabled || peerNames.isEmpty)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            } footer: {
                Text(PasteboardAccess.explanation(enabled: enabled, peerNames: peerNames))
            }
            if let status {
                Section {
                    Label(status, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            Section {
                if history.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text("Nothing copied yet.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(history) { item in
                        HStack(alignment: .center, spacing: 12) {
                            if let thumbnail = item.thumbnail {
                                Image(uiImage: thumbnail)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else {
                                Image(systemName: "text.quote")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.text ?? String(localized: "Photo"))
                                    .lineLimit(3)
                                Group {
                                    if let source = item.source { Text(source).lineLimit(1) }
                                    if let time = item.time {
                                        Text(time.formatted(date: .abbreviated, time: .shortened))
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                copy(item.id)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Copy")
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
                HStack {
                    Text("Recent")
                    Spacer()
                    if !history.isEmpty {
                        Button("Clear all", role: .destructive, action: clear)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

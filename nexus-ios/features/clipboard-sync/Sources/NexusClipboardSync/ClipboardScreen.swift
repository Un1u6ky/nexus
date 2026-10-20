import SwiftUI

struct ClipboardSyncView: View {
    var peerNames: [String]
    @Binding var enabled: Bool
    var status: String?
    var history: [ClipboardHistoryItem]
    var paste: () -> Void
    var copy: (UUID) -> Void

    var body: some View {
        List {
            Section {
                Toggle("Sync clipboard", isOn: $enabled)
                Button("Paste", action: paste)
                    .disabled(!enabled || peerNames.isEmpty)
            } footer: {
                Text(PasteboardAccess.explanation(enabled: enabled, peerNames: peerNames))
            }
            if let status {
                Text(status)
                    .foregroundStyle(.red)
            }
            Section("Recent") {
                if history.isEmpty {
                    Text("Nothing copied yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(history) { item in
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                if let thumbnail = item.thumbnail {
                                    Image(uiImage: thumbnail)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxWidth: 280, maxHeight: 120, alignment: .leading)
                                }
                                Text(item.text ?? "Photo")
                                    .lineLimit(4)
                            }
                            Spacer()
                            Button("Copy") { copy(item.id) }
                        }
                    }
                }
            }
        }
    }
}

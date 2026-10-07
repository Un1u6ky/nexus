import NexusCore
import SwiftUI

struct ClipboardSyncView: View {
    @ObservedObject var model: AppModel

    private var peers: [NearbyDevice] {
        model.devices.filter { $0.trust == .trusted }
    }

    private var selected: NearbyDevice? {
        peers.first { $0.deviceId == model.selectedID }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("Refresh") { model.refresh() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                List(selection: $model.selectedID) {
                    if peers.isEmpty {
                        ContentUnavailableView(
                            "No trusted computers",
                            systemImage: "doc.on.clipboard",
                            description: Text("Pair a computer in File transfer. It shows up here.")
                        )
                    } else {
                        ForEach(peers) { device in
                            Text(device.deviceName)
                                .tag(device.deviceId)
                        }
                    }
                }
            }
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                Text("Clipboard sync")
                    .font(.title2.bold())
                if let selected {
                    Text("Copy with Command+C. Paste on \(selected.deviceName) with its usual Paste.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Select a trusted computer. Command+C on this Mac then goes to its clipboard.")
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    Text(model.clipboardText.isEmpty ? "Nothing synced yet." : model.clipboardText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                if let status = model.statusMessage, !status.isEmpty {
                    Text(status)
                        .foregroundStyle(.red)
                }
                Spacer()
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onChange(of: model.selectedID) { _, _ in
            model.syncClipboardWatch()
        }
        .onAppear { model.syncClipboardWatch() }
    }
}

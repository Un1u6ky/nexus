import AppKit
import NexusCore
import SwiftUI

struct ClipboardSyncView: View {
    @ObservedObject var model: AppModel

    private var peers: [NearbyDevice] {
        model.devices.filter { $0.trust == .trusted }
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
                List {
                    if peers.isEmpty {
                        ContentUnavailableView(
                            "No trusted computers",
                            systemImage: "doc.on.clipboard",
                            description: Text("Pair a computer in File transfer. It shows up here.")
                        )
                    } else {
                        ForEach(peers) { device in
                            Text(device.deviceName)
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
                Toggle("Sync clipboard", isOn: $model.clipboardEnabled)
                    .toggleStyle(.switch)
                if !model.clipboardEnabled {
                    Text("Clipboard sync is off. Copies stay on this Mac.")
                        .foregroundStyle(.secondary)
                } else if peers.isEmpty {
                    Text("Pair a computer in File transfer. A copy on this Mac then goes to its clipboard.")
                        .foregroundStyle(.secondary)
                } else if peers.count == 1, let peer = peers.first {
                    Text("Copy text or a photo with Command+C. Paste on \(peer.deviceName) with its usual Paste.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Copy text or a photo with Command+C. Paste on a trusted computer with its usual Paste.")
                        .foregroundStyle(.secondary)
                }
                ScrollView {
                    if let data = model.clipboardPreview, let image = NSImage(data: data) {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)
                            Text("Photo")
                        }
                    } else {
                        Text(model.clipboardText.isEmpty ? "Nothing synced yet." : model.clipboardText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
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
        .onAppear { model.syncClipboardWatch() }
    }
}

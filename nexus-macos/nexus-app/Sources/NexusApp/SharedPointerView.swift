import NexusCore
import SwiftUI

struct SharedPointerView: View {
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
                List(selection: Binding(get: { model.pointerTarget }, set: { id in
                    if let id { model.selectPointer(id) }
                })) {
                    if peers.isEmpty {
                        ContentUnavailableView(
                            "No trusted computers",
                            systemImage: "cursorarrow.motionlines",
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
                Text("Shared pointer")
                    .font(.title2.bold())
                Toggle("Share pointer", isOn: $model.sharedPointerEnabled)
                    .toggleStyle(.switch)
                if !model.sharedPointerEnabled {
                    Text("Shared pointer is off. The pointer stays on this Mac.")
                        .foregroundStyle(.secondary)
                } else if peers.isEmpty {
                    Text("Pair a computer in File transfer. The pointer can then leave either side of this screen.")
                        .foregroundStyle(.secondary)
                } else if let peer = peers.first(where: { $0.deviceId == model.pointerTarget }) ?? (peers.count == 1 ? peers.first : nil) {
                    let seen = model.pointerNeighbors.contains { $0.id == peer.deviceId }
                    Text(seen
                        ? "Move the pointer off the left or right edge. It appears on the opposite side of \(peer.deviceName). Come back through the far edge of that screen."
                        : "\(peer.deviceName) has shared pointer turned off.")
                        .foregroundStyle(.secondary)
                    if model.pointerAway {
                        Text("The pointer is on \(peer.deviceName).")
                    }
                } else {
                    Text("Select the computer that sits to the right of this screen.")
                        .foregroundStyle(.secondary)
                }
                if model.pointerNeedsAccessibility {
                    Text("Allow Nexus in Accessibility settings so the pointer can leave this screen.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { model.syncPointer() }
    }
}

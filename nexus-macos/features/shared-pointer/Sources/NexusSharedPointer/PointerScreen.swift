import SwiftUI

public struct PointerComputer: Identifiable, Equatable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public struct SharedPointerView: View {
    var peers: [PointerComputer]
    @Binding var enabled: Bool
    @Binding var keyboard: Bool
    var target: UUID?
    var neighborIDs: Set<UUID>
    var announced: Set<UUID>
    var away: Bool
    var needsAccessibility: Bool
    var refresh: () -> Void
    var select: (UUID) -> Void
    var appear: () -> Void

    public init(
        peers: [PointerComputer],
        enabled: Binding<Bool>,
        keyboard: Binding<Bool>,
        target: UUID?,
        neighborIDs: Set<UUID>,
        announced: Set<UUID>,
        away: Bool,
        needsAccessibility: Bool,
        refresh: @escaping () -> Void,
        select: @escaping (UUID) -> Void,
        appear: @escaping () -> Void
    ) {
        self.peers = peers
        _enabled = enabled
        _keyboard = keyboard
        self.target = target
        self.neighborIDs = neighborIDs
        self.announced = announced
        self.away = away
        self.needsAccessibility = needsAccessibility
        self.refresh = refresh
        self.select = select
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
                List(selection: Binding(get: { target }, set: { id in
                    if let id { select(id) }
                })) {
                    if peers.isEmpty {
                        ContentUnavailableView(
                            "No trusted computers",
                            systemImage: "cursorarrow.motionlines",
                            description: Text("Confirm a device on the Confirm devices page. It shows up here.")
                        )
                    } else {
                        ForEach(peers) { device in
                            Text(device.name)
                                .tag(device.id)
                        }
                    }
                }
            }
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                Toggle("Share pointer", isOn: $enabled)
                    .toggleStyle(.switch)
                if enabled {
                    Toggle("Shared Keyboard", isOn: $keyboard)
                        .toggleStyle(.switch)
                }
                if !enabled {
                    Text("Shared pointer is off. The pointer stays on this Mac.")
                        .foregroundStyle(.secondary)
                } else if peers.isEmpty {
                    Text("Confirm a device on the Confirm devices page. The pointer can then leave either side of this screen.")
                        .foregroundStyle(.secondary)
                } else if let peer = peers.first(where: { $0.id == target }) ?? (peers.count == 1 ? peers.first : nil) {
                    Text(PointerStatus.text(name: peer.name, announced: announced.contains(peer.id), heard: neighborIDs.contains(peer.id)))
                        .foregroundStyle(.secondary)
                    if away {
                        Text("The pointer is on \(peer.name).")
                    }
                } else {
                    Text("Select the computer that sits to the right of this screen.")
                        .foregroundStyle(.secondary)
                }
                if needsAccessibility {
                    Text("Allow Nexus in Accessibility settings so the pointer can leave this screen.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear(perform: appear)
    }
}

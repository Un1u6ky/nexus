import NexusCore
import SwiftUI

public struct PointerComputer: Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var platform: DevicePlatform

    public init(id: UUID, name: String, platform: DevicePlatform = .macos) {
        self.id = id
        self.name = name
        self.platform = platform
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
        Form {
            Section {
                Toggle("Share pointer", isOn: $enabled)
                if enabled {
                    Toggle("Share keyboard", isOn: $keyboard)
                }
            } footer: {
                Text(statusLine)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if enabled, away, let peer = activePeer {
                Section {
                    Label("The pointer is on \(peer.name).", systemImage: "cursorarrow.rays")
                        .symbolEffect(.pulse)
                }
            }
            if needsAccessibility {
                Section {
                    Label("Allow Nexus in Accessibility settings so the pointer can leave this screen.", systemImage: "hand.raised.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section("Other computer") {
                if peers.isEmpty {
                    Label("Confirm a device on the Confirm devices page. It shows up here.", systemImage: "checkmark.shield")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(peers) { device in
                        Button {
                            select(device.id)
                        } label: {
                            HStack {
                                Label {
                                Text(device.name)
                            } icon: {
                                PlatformMark(device.platform)
                                    .frame(width: 18, height: 18)
                                    .foregroundStyle(.tint)
                            }
                                Spacer()
                                if target == device.id {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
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

    private var activePeer: PointerComputer? {
        peers.first(where: { $0.id == target }) ?? (peers.count == 1 ? peers.first : nil)
    }

    private var statusLine: String {
        if !enabled {
            return String(localized: "Shared pointer is off. The pointer stays on this Mac.")
        }
        if peers.isEmpty {
            return String(localized: "Confirm a device on the Confirm devices page. The pointer can then leave either side of this screen.")
        }
        if let peer = activePeer {
            return PointerStatus.text(name: peer.name, announced: announced.contains(peer.id), heard: neighborIDs.contains(peer.id))
        }
        return String(localized: "Select the computer that sits to the right of this screen.")
    }
}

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
    @Binding var side: PointerSide
    var target: UUID?
    var neighborIDs: Set<UUID>
    var announced: Set<UUID>
    var away: Bool
    var needsAccessibility: Bool
    var select: (UUID) -> Void
    var appear: () -> Void

    public init(
        peers: [PointerComputer],
        enabled: Binding<Bool>,
        keyboard: Binding<Bool>,
        side: Binding<PointerSide>,
        target: UUID?,
        neighborIDs: Set<UUID>,
        announced: Set<UUID>,
        away: Bool,
        needsAccessibility: Bool,
        select: @escaping (UUID) -> Void,
        appear: @escaping () -> Void
    ) {
        self.peers = peers
        _enabled = enabled
        _keyboard = keyboard
        _side = side
        self.target = target
        self.neighborIDs = neighborIDs
        self.announced = announced
        self.away = away
        self.needsAccessibility = needsAccessibility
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
            if peers.count != 1 {
                Section("Other computer") {
                    if peers.isEmpty {
                        Label("Add a device on the Devices page. It shows up here.", systemImage: "checkmark.shield")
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
            if !peers.isEmpty {
                Section {
                    Picker("Other computer stands", selection: $side) {
                        Text("Find out myself").tag(PointerSide.automatic)
                        Text("On the left").tag(PointerSide.left)
                        Text("On the right").tag(PointerSide.right)
                    }
                    PointerArrangement(side: side, name: activePeer?.name ?? String(localized: "Other computer"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } header: {
                    Text("Arrangement")
                } footer: {
                    Text(side == .automatic
                        ? String(localized: "The pointer goes to the other computer from either side of this screen.")
                        : String(localized: "The pointer goes to the other computer only from this side. The other edge stays an edge."))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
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
            return String(localized: "Add a device on the Devices page. The pointer can then leave this screen.")
        }
        if let peer = activePeer {
            return PointerStatus.text(name: peer.name, announced: announced.contains(peer.id), heard: neighborIDs.contains(peer.id))
        }
        return String(localized: "Select the computer that sits to the right of this screen.")
    }
}

/// This Mac and the other computer as two screens side by side. With Find out myself the other computer
/// shows on both sides, dashed: the pointer can leave by either one.
private struct PointerArrangement: View {
    let side: PointerSide
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            if side != .right { other(dashed: side == .automatic) }
            screen(String(localized: "This Mac"), here: true)
            if side != .left { other(dashed: side == .automatic) }
        }
        .accessibilityElement(children: .combine)
    }

    private func other(dashed: Bool) -> some View {
        screen(name, here: false)
            .opacity(dashed ? 0.6 : 1)
            .overlay {
                if dashed {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
            }
    }

    private func screen(_ title: String, here: Bool) -> some View {
        Text(title)
            .font(.caption.weight(here ? .semibold : .regular))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(6)
            .frame(width: 120, height: 72)
            .background(here ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if here {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
    }
}

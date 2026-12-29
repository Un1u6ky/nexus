import NexusRemoteDesktop
import SwiftUI

public struct VirtualDisplayView: View {
    @ObservedObject var model: VirtualDisplayController
    @ObservedObject var desktop: DesktopController
    var identity: () -> (id: UUID, name: String)?
    /// The computer chosen in the toolbar: only it is listed. Nil lists every computer found.
    var only: (id: UUID, name: String)?
    /// The phone's tile as on the Devices page, from the window: the iPhone and Android in their own colours.
    var phoneIcon: (UUID) -> AnyView
    /// An optional section built by the window, such as Nexus Direct buttons for nearby computers.
    var directSection: AnyView?

    public init(model: VirtualDisplayController, identity: @escaping () -> (id: UUID, name: String)?, only: (id: UUID, name: String)? = nil, phoneIcon: @escaping (UUID) -> AnyView, directSection: AnyView? = nil) {
        self.model = model
        self.desktop = model.desktop
        self.identity = identity
        self.only = only
        self.phoneIcon = phoneIcon
        self.directSection = directSection
    }

    private var shown: [DesktopPeer] {
        guard let only else { return desktop.peers }
        return desktop.peers.filter { $0.id == only.id }
    }

    /// The trusted phones. A phone is only ever a display: it asks from its own Nexus once Add Display is pressed here.
    private var phones: [DesktopComputer] {
        guard let only else { return desktop.phones }
        return desktop.phones.filter { $0.id == only.id }
    }

    /// True when the toolbar picked a phone: it cannot offer itself, so only the phone list is shown.
    private var onlyPhone: Bool {
        guard let only else { return false }
        return desktop.phones.contains { $0.id == only.id }
    }

    private func phoneDetail(_ phone: DesktopComputer) -> String {
        if desktop.displayViewer == phone.id { return String(localized: "This Mac's display now") }
        if !phone.online { return String(localized: "Offline") }
        return desktop.sharing
            ? String(localized: "Press Use as Display in Nexus on the phone.")
            : String(localized: "Press Add Display, then Use as Display in Nexus on the phone.")
    }

    public var body: some View {
        Form {
            if let directSection {
                directSection
            }
            if !onlyPhone {
                Section {
                    if shown.isEmpty {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.on.rectangle")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                                .modifier(WaitingPulse())
                            Text(only.map { String(localized: "Waiting for \($0.name) to offer itself as a display…") } ?? String(localized: "Looking for computers that want an extra display…"))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    } else {
                        ForEach(shown) { peer in
                            HStack(spacing: 12) {
                                Image(systemName: "rectangle.on.rectangle")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 30, height: 30)
                                    .background(Color.teal.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.name)
                                        .fontWeight(.medium)
                                    Text("On the local network")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Use as Display", systemImage: "arrow.up.left.and.arrow.down.right") { model.use(peer) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                } header: {
                    Text("Be a display for another computer")
                } footer: {
                    Text("This screen fills with the other computer's new display. Press Control-Option-Shift-D to leave.")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(desktop.sharing ? Color.green : Color.secondary.opacity(0.6))
                            .frame(width: 8, height: 8)
                        Text(desktop.status)
                    }
                }
                Picker("Refresh rate", selection: Binding(
                    get: { model.framesPerSecond },
                    set: { model.setFrameRate($0) }
                )) {
                    Text("60 Hz").tag(60)
                    Text("120 Hz").tag(120)
                }
                .pickerStyle(.segmented)
                HStack {
                    Spacer()
                    if desktop.sharing {
                        Button("Stop", role: .destructive) { model.stop() }
                    } else {
                        Button("Add Display") {
                            guard let identity = identity() else { return }
                            model.offer(id: identity.id, name: identity.name)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } header: {
                Text("Extend this Mac")
            } footer: {
                Text("Another computer's screen becomes a display of this Mac, sized to that screen. It stops screen sharing while it waits.")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !phones.isEmpty {
                Section {
                    ForEach(phones, id: \.id) { phone in
                        HStack(spacing: 12) {
                            phoneIcon(phone.id)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(phone.name)
                                    .fontWeight(.medium)
                                Text(phoneDetail(phone))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if desktop.displayViewer == phone.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                } header: {
                    Text("Phones")
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            desktop.onHostStopped = { DesktopWindow.presentHostStopped() }
            desktop.onViewerDismissed = { DesktopWindow.closeQuietly() }
            desktop.browse(selfID: identity()?.id)
        }
        .sheet(item: $desktop.incoming, onDismiss: { desktop.incomingDismissed() }) { request in
            VStack(alignment: .leading, spacing: 16) {
                Text("\(request.name) wants to be a display of this Mac")
                    .font(.title2.bold())
                Text("Allow this only if you recognize the computer. It will show the new display and control the pointer.")
                HStack {
                    Spacer()
                    Button("Reject", role: .cancel) { desktop.reject() }
                        .keyboardShortcut(.cancelAction)
                    Button("Allow") { desktop.allow() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 440)
        }
    }
}

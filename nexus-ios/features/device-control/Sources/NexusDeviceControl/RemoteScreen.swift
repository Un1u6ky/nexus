import SwiftUI

/// The Remote tab: this iPhone controls a trusted computer. Nothing here controls the iPhone itself.
struct RemoteScreen: View {
    var computers: [FeaturePeer]
    @Binding var selection: UUID?
    var state: ControlState?
    var error: String?
    var command: (String, String, Double?) -> Void
    var refresh: () -> Void
    var trackpad: (() -> Void)? = nil
    var showsControls = true
    @State private var volume = 0.5
    @State private var editing = false
    @State private var askShutDown = false

    private var chosen: FeaturePeer? {
        guard let selection else { return computers.first }
        return computers.first { $0.id == selection }
    }

    private func can(_ action: String) -> Bool {
        state?.actions.contains(action) ?? true
    }

    var body: some View {
        List {
            if computers.isEmpty {
                Section {
                    Label("No trusted computer with a remote is nearby.", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("A computer with Nexus open shows here. Turn on Remote control on the computer first.")
                }
            } else {
                Section {
                    Picker("Computer", selection: Binding(get: { chosen?.id }, set: { selection = $0; refresh() })) {
                        if chosen == nil { Text("Not connected").tag(nil as UUID?) }
                        ForEach(computers) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if let trackpad {
                        Button(action: trackpad) {
                            Label("Trackpad", systemImage: "computermouse")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.subheadline)
                    }
                }
                if showsControls && chosen != nil {
                    Section("Media") {
                        HStack(spacing: 0) {
                            bigButton("backward.fill", label: String(localized: "Previous")) { command(FeatureName.mediaControl, "previous", nil) }
                            bigButton("playpause.fill", label: String(localized: "Play or pause"), large: true) { command(FeatureName.mediaControl, "play-pause", nil) }
                            bigButton("forward.fill", label: String(localized: "Next")) { command(FeatureName.mediaControl, "next", nil) }
                        }
                        .padding(.vertical, 8)
                    }
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                command(FeatureName.deviceControl, "volume-down", nil)
                            } label: {
                                Image(systemName: "speaker.minus.fill")
                            }
                            .accessibilityLabel("Volume down")
                            Slider(value: $volume, in: 0...1) { moving in
                                editing = moving
                                if !moving { command(FeatureName.deviceControl, "set-volume", volume) }
                            }
                            .disabled(state?.volume == nil && state != nil)
                            Button {
                                command(FeatureName.deviceControl, "volume-up", nil)
                            } label: {
                                Image(systemName: "speaker.plus.fill")
                            }
                            .accessibilityLabel("Volume up")
                        }
                        .buttonStyle(.borderless)
                        .font(.title3)
                        // The level sits in the card, at the end of the mute row.
                        HStack {
                            Button {
                                command(FeatureName.deviceControl, "mute", nil)
                            } label: {
                                Label(state?.muted == true ? String(localized: "Unmute") : String(localized: "Mute"), systemImage: state?.muted == true ? "speaker.slash.fill" : "speaker.fill")
                            }
                            Spacer(minLength: 8)
                            if let level = state?.volume {
                                Text(verbatim: "\(Int((level * 100).rounded())) %" + (state?.muted == true ? " · " + String(localized: "muted") : ""))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Volume")
                    }
                    Section {
                        HStack(spacing: 0) {
                            tile("lock.fill", String(localized: "Lock"), enabled: can("lock")) { command(FeatureName.deviceControl, "lock", nil) }
                            tile("display", String(localized: "Display off"), enabled: can("display-sleep")) { command(FeatureName.deviceControl, "display-sleep", nil) }
                            tile("moon.fill", String(localized: "Sleep"), enabled: can("sleep")) { command(FeatureName.deviceControl, "sleep", nil) }
                        }
                        .padding(.vertical, 6)
                        // Apart at the bottom, where it is not hit by chance. An older computer refuses the command,
                        // so the button waits until the computer offers it.
                        Button(role: .destructive) { askShutDown = true } label: {
                            Label {
                                Text("Shut down")
                            } icon: {
                                Image(systemName: "power")
                                    .foregroundStyle(.red)
                            }
                        }
                        .disabled(state?.actions.contains("shutdown") != true)
                    } header: {
                        Text("Computer")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { refresh() }
        .task(id: chosen?.id) {
            if chosen != nil { refresh() }
        }
        .onChange(of: state?.volume) { _, value in
            if let value, !editing { volume = value }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: state)
        .alert(String(localized: "Shut down \(chosen?.name ?? "")?"), isPresented: $askShutDown) {
            Button("Shut down", role: .destructive) { command(FeatureName.deviceControl, "shutdown", nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apps on the computer may ask to save first. Nexus on it stops until it is turned on again.")
        }
    }

    private func bigButton(_ symbol: String, label: String, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(large ? .system(size: 38) : .system(size: 26))
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(LocalizedStringKey(label))
    }

    private func tile(_ symbol: String, _ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.title2)
                    .frame(width: 54, height: 54)
                    .background(Color.accentColor.opacity(enabled ? 0.15 : 0.05), in: Circle())
                Text(LocalizedStringKey(title)).font(.caption)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
    }
}

import NexusCore
import NexusFeatureMenu
import NexusMediaStreaming
import NexusRemoteAudio
import NexusRemoteCamera
import SwiftUI

/// Media: one tab at a time — this Mac's sound on the other device and the other device's sound here, the
/// other device's camera, or its microphone into Nexus Microphone — for the device picked in the toolbar.
/// A trusted computer can also ask this Mac for its own camera or microphone; the rows then say "Sending to …".
struct MediaPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var streaming: MediaStreamingModel
    /// The tab on screen: sound, camera, or microphone.
    let area: AppArea
    let pageVisibility: PageVisibility
    /// The device from the toolbar, nil when no trusted device is known.
    var phone: TrustedDeviceRecord?
    /// The device can play this Mac's sound right now.
    var peerTakesSound: Bool

    @State private var preview = false

    var body: some View {
        Form {
            switch area {
            case .remoteCamera:
                Section {
                    if model.browserCameraActive {
                        HStack(spacing: 12) {
                            RowIcon(symbol: "camera.fill", color: .pink)
                            Text("Camera in use by a browser")
                            Spacer()
                            Button("Stop") { model.stopBrowserMedia() }
                        }
                    }
                    cameraRow
                } footer: {
                    sharedSessionNote
                }
            case .remoteAudio:
                Section {
                    if model.browserMicrophoneActive {
                        HStack(spacing: 12) {
                            RowIcon(symbol: "mic.fill", color: .red)
                            Text("Microphone in use by a browser")
                            Spacer()
                            Button("Stop") { model.stopBrowserMedia() }
                        }
                    }
                    microphoneRow
                } footer: {
                    sharedSessionNote
                }
            case .mediaStreaming:
                Section {
                    soundRow
                    hearingRow
                }
            default:
                EmptyView()
            }
            if area == .remoteCamera, preview, model.canStopCamera {
                Section("Preview") {
                    CameraPreview(playback: model.cameraPlayback)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .onAppear { model.microphoneDriver = MicrophoneDriver.currentStatus() }
        .onDisappear { model.cancelMediaStart() }
        .onChange(of: phone?.deviceId) { _, _ in model.cancelMediaStart() }
        .onChange(of: area) { _, _ in model.cancelMediaStart() }
        .onChange(of: model.trusting) { _, current in
            if current == nil { model.cancelMediaStart() }
        }
    }

    /// Camera and microphone are one more tab away, but they still share one session with this one.
    @ViewBuilder
    private var sharedSessionNote: some View {
        if let id = phone?.deviceId, model.pendingMedia == id ||
            model.devices.contains(where: { $0.deviceId == id && $0.canTryDirect }),
           let message = model.statusMessage {
            Text(verbatim: message)
        }
        let other: AppArea = area == .remoteCamera ? .remoteAudio : .remoteCamera
        if pageVisibility.shows(other) {
            Text("Camera and microphone share one session: stopping one leaves the other running.")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var cameraRow: some View {
        HStack(spacing: 12) {
            RowIcon(symbol: "camera.fill", color: .pink)
            VStack(alignment: .leading, spacing: 2) {
                Text("Camera")
                if model.sendingCamera {
                    Text("Sending to \(model.sendingPeerName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.cameraState)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                RowError(text: model.sendingCamera ? nil : (model.cameraError ?? model.cameraSendingError))
            }
            Spacer()
            if model.sendingCamera {
                Button("Stop") { model.stopSendingLocalMedia(camera: true) }
            } else if model.canStopCamera {
                HStack(spacing: 6) {
                    Text("Preview")
                        .foregroundStyle(.secondary)
                    Toggle("Preview", isOn: $preview)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }
                Button("Stop", action: model.stopRemoteCamera)
            } else {
                startButton(camera: true)
            }
        }
    }

    private var microphoneRow: some View {
        HStack(spacing: 12) {
            RowIcon(symbol: "mic.fill", color: .red)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "\(String(localized: "Microphone")) → Nexus Microphone")
                if model.sendingMicrophone {
                    Text("Sending to \(model.sendingPeerName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if model.canStopAudio {
                    LevelDots(level: model.microphoneLevel)
                } else if model.microphoneDriver == .missing || model.microphoneDriver == .outdated {
                    Text(model.microphoneDriver == .missing
                        ? String(localized: "Nexus Microphone is not installed.")
                        : String(localized: "This copy of Nexus has a newer Nexus Microphone."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text(model.microphoneState)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                RowError(text: model.sendingMicrophone ? nil : (model.microphoneError ?? model.microphoneSendingError))
            }
            Spacer()
            if model.microphoneDriver == .missing || model.microphoneDriver == .outdated, !model.canStopAudio, !model.sendingMicrophone {
                Button(model.microphoneDriver == .missing ? LocalizedStringKey("Install") : LocalizedStringKey("Update"), action: model.installMicrophoneDriver)
                    .disabled(model.installingMicrophoneDriver)
            }
            if model.sendingMicrophone {
                Button("Stop") { model.stopSendingLocalMedia(camera: false) }
            } else if model.canStopAudio {
                Button("Stop", action: model.stopRemoteAudio)
            } else {
                startButton(camera: false)
            }
        }
    }

    @ViewBuilder
    private func startButton(camera: Bool) -> some View {
        if let id = phone?.deviceId, model.pendingMedia == id {
            ProgressView().controlSize(.small)
            Button("Cancel", action: model.cancelMediaStart)
        } else {
            Button("Start") {
                if let id = phone?.deviceId { model.startRemoteMedia(from: id, camera: camera) }
            }
            .disabled(phone == nil || model.trusting != nil)
        }
    }

    private var soundRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RowIcon(symbol: "speaker.wave.2.fill", color: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mac sound → \(phone?.deviceName ?? String(localized: "the other device"))")
                    Text(streaming.status ?? (streaming.playing != nil
                        ? String(localized: "Playing on \(phone?.deviceName ?? String(localized: "the other device"))")
                        : String(localized: "The other device and its headphones work as a speaker.")))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if streaming.playing != nil {
                    Button("Stop", action: streaming.stop)
                } else {
                    Button("Start") {
                        if let id = phone?.deviceId { streaming.start(id) }
                    }
                    .disabled(!peerTakesSound)
                }
            }
            Toggle(isOn: $streaming.muteHere) { Text("Mute this Mac while \(phone?.deviceName ?? String(localized: "the other device")) plays") }
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.leading, 40)
        }
    }

    private var hearingRow: some View {
        HStack(spacing: 12) {
            RowIcon(symbol: "headphones", color: .indigo)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(streaming.hearing ?? phone?.deviceName ?? String(localized: "The other device")) sound → Mac")
                if let status = streaming.hearingStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let name = streaming.hearing {
                Text("Playing the sound of \(name)")
                    .foregroundStyle(.secondary)
                Button("Stop", action: streaming.stopHearing)
            } else {
                Text("Nothing is playing")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A white symbol on a small coloured tile, as in System Settings.
private struct RowIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// The microphone level as a row of small squares: green, then orange near the top.
private struct LevelDots: View {
    var level: Double
    private let count = 24

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color(index))
                    .frame(width: 7, height: 7)
            }
        }
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityLabel("Microphone level")
    }

    private func color(_ index: Int) -> Color {
        let lit = Int((min(1, max(0, level)) * Double(count)).rounded())
        guard index < lit else { return Color.primary.opacity(0.12) }
        if index >= count - 4 { return .red }
        return index >= count - 10 ? .orange : .green
    }
}

/// Why a row's action did not work, in red under its state.
private struct RowError: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .topLeading) {
            NavigationStack {
                screen
                    .navigationTitle("Nexus")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                model.menuOpen.toggle()
                            } label: {
                                Image(systemName: "line.3.horizontal")
                                    .font(.system(size: 22, weight: .semibold))
                                    .frame(width: 36, height: 32)
                            }
                            .accessibilityLabel("Menu")
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                model.settingsOpen = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("Settings")
                        }
                    }
            }

        }
        .overlay {
            GeometryReader { geo in
                let menuWidth = geo.size.width * 0.55
                ZStack(alignment: .leading) {
                    Color.black.opacity(model.menuOpen ? 0.35 : 0)
                        .onTapGesture { model.menuOpen = false }
                    MenuDrawer(area: model.area) { area in
                        model.selectArea(area)
                        model.menuOpen = false
                    }
                    .frame(width: menuWidth, height: geo.size.height, alignment: .top)
                    .background(Color(.systemBackground))
                    .offset(x: model.menuOpen ? 0 : -menuWidth)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()
            .allowsHitTesting(model.menuOpen)
            .accessibilityHidden(!model.menuOpen)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: model.menuOpen)
        .task { model.start() }
        .onChange(of: scenePhase) { _, phase in
            model.setActive(phase == .active)
        }
        .sheet(isPresented: $model.settingsOpen) {
            SettingsView(model: model)
        }
        .sheet(item: $model.pairingPrompt) { prompt in
            PairingSheet(prompt: prompt, allow: model.allowPairing, reject: model.rejectPairing)
        }
        .sheet(item: $model.incomingOffer) { offer in
            IncomingSheet(offer: offer, directory: model.saveDirectory, accept: model.acceptIncoming, decline: model.declineIncoming, chooseDirectory: model.chooseSaveDirectory)
        }
        .fileImporter(isPresented: $model.importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                model.send(urls: urls)
            }
        }
        .sheet(isPresented: $model.choosingShareTarget) {
            ShareTargetSheet(devices: model.devices.filter(\.canSendFiles)) { device in
                model.sendShared(to: device.deviceId)
            }
        }
    }

    @ViewBuilder
    private var screen: some View {
        if model.area == .fileTransfer {
            FileTransferView(
                section: $model.section,
                startupError: model.startupError,
                devices: model.devices,
                selectedID: $model.selectedID,
                sendShared: { model.sendShared(to: $0) },
                refresh: model.refresh,
                trusted: model.trusted,
                removeTrusted: model.removeTrusted,
                blockTrusted: model.blockTrusted,
                logs: model.logs,
                selectedDevice: model.selectedDevice,
                setImporting: { model.importing = true },
                statusMessage: $model.statusMessage,
                send: { model.send(urls: $0) },
                transfers: model.visibleTransfers,
                cancel: model.cancel,
                dismiss: model.dismiss
            )
        } else if model.area == .remoteCamera {
            CameraStatusView(detail: model.cameraDetail, cameraOn: model.cameraOn, connected: model.cameraConnected, stop: { model.stopCamera() })
        } else if model.area == .remoteAudio {
            AudioStatusView(detail: model.audioDetail, microphoneOn: model.microphoneOn, connected: model.microphoneConnected, stop: { model.stopMicrophone() })
        } else if model.area == .findDevice {
            FindDeviceScreen(
                peers: model.findPeers.map { FindPeer(id: $0.deviceId, name: $0.deviceName) },
                playingHere: model.findPlaying,
                play: model.playFind,
                stopRemote: model.stopRemoteFind,
                stopHere: model.stopLocalFind
            )
        } else if model.area == .device {
            DeviceScreen(localName: model.deviceName, local: model.localDevice, peers: model.deviceRows, caption: "This iPhone")
        } else {
            ClipboardSyncView(
                peerNames: model.devices.filter { $0.trust == .trusted }.map(\.deviceName),
                enabled: $model.clipboardEnabled,
                status: model.statusMessage,
                history: model.clipboardHistory,
                paste: model.pasteClipboard,
                copy: model.copyClipboardItem
            )
        }
    }
}

private struct ShareTargetSheet: View {
    var devices: [NearbyDevice]
    var choose: (NearbyDevice) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(devices) { device in
                Button {
                    choose(device)
                    dismiss()
                } label: {
                    DeviceRow(device: device)
                }
            }
            .navigationTitle("Send to")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

private struct MenuDrawer: View {
    var area: AppArea
    var choose: (AppArea) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nexus")
                .font(.title2.bold())
                .padding(.horizontal, 20)
                .padding(.top, 64)
                .padding(.bottom, 12)
            ForEach(AppArea.allCases) { item in
                Button {
                    choose(item)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: menuSymbol(item))
                            .frame(width: 24)
                        Text(item.rawValue)
                        Spacer()
                    }
                    .foregroundStyle(area == item ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(area == item ? Color.accentColor.opacity(0.14) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private func menuSymbol(_ item: AppArea) -> String {
        switch item {
        case .fileTransfer:
            return "arrow.left.arrow.right"
        case .clipboardSync:
            return "doc.on.clipboard"
        case .remoteCamera:
            return "camera"
        case .remoteAudio:
            return "mic"
        case .findDevice:
            return "speaker.wave.3"
        case .device:
            return "info.circle"
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("This iPhone") {
                    TextField("Name", text: $model.nameDraft)
                    Button("Save name") { model.renameDevice(model.nameDraft) }
                        .disabled(model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section {
                    Text(model.saveDirectory.lastPathComponent)
                    Button("Choose folder") { model.choosingFolder = true }
                } header: {
                    Text("Save folder")
                } footer: {
                    Text("Incoming files are saved here.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $model.choosingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.chooseSaveDirectory(url)
                }
            }
        }
    }
}

private struct PairingSheet: View {
    let prompt: PairingPrompt
    let allow: () -> Void
    let reject: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(prompt.deviceName)
                    .font(.title2.bold())
                Text("\(prompt.platform) wants to pair. Compare this code on both screens. Allow asks for Face ID, Touch ID, or your passcode.")
                    .foregroundStyle(.secondary)
                Text(prompt.fingerprintHex)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                HStack {
                    Button("Reject", role: .destructive, action: reject)
                    Spacer()
                    Button("Allow", action: allow)
                        .buttonStyle(.borderedProminent)
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("Pair")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}


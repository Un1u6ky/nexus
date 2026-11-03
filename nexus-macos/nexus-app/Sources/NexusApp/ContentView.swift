import AppKit
import ApplicationServices
import NexusRemoteDesktop
import NexusClipboardSync
import NexusCore
import NexusDeviceContext
import NexusFeatureMenu
import NexusFindDevice
import NexusFileTransfer
import NexusRemoteAudio
import NexusRemoteCamera
import NexusSharedPointer
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var desktop: DesktopController

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                header
                if model.settingsOpen {
                    SettingsView(model: model)
                } else if let feature = model.plannedFeature {
                    PlannedFeatureView(feature: feature)
                } else if model.area == .devices {
                    DevicesScreen(
                        devices: model.devices,
                        trusted: model.trusted,
                        statusMessage: model.statusMessage,
                        trusting: model.trusting,
                        trust: model.trustDevice,
                        removeTrusted: model.removeTrusted,
                        blockTrusted: model.blockTrusted
                    )
                } else if model.area == .fileTransfer {
                    FileTransferScreen(
                        section: $model.section,
                        devices: model.devices,
                        selectedID: $model.selectedID,
                        logs: model.logs,
                        verbose: Binding(get: { model.verboseLogs }, set: { model.setVerbose($0) }),
                        nameDraft: $model.nameDraft,
                        rename: model.renameDevice,
                        startupError: model.startupError,
                        selected: model.selectedDevice,
                        transfers: model.visibleTransfers,
                        dropTargeted: $model.dropTargeted,
                        statusMessage: model.statusMessage,
                        refresh: model.refresh,
                        send: { model.importing = true },
                        paste: model.pasteCopiedFiles,
                        cancel: model.cancel,
                        dismiss: model.dismiss,
                        drop: { model.send(urls: $0) },
                        watchPaste: model.watchFilePaste
                    )
                } else if model.area == .remoteDesktop {
                    RemoteDesktopView(desktop: desktop, identity: { model.localIdentity() })
                } else if model.area == .clipboardSync {
                    ClipboardSyncView(
                        peers: model.devices.filter { $0.trust == .trusted }.map { ClipboardPeer(id: $0.deviceId, name: $0.deviceName) },
                        enabled: $model.clipboardEnabled,
                        history: model.clipboardHistory,
                        status: model.statusMessage,
                        refresh: model.refresh,
                        copy: model.copyClipboardItem,
                        appear: model.syncClipboardWatch
                    )
                } else if model.area == .remoteCamera {
                    RemoteCameraView(
                        phones: model.cameraPhones,
                        selection: model.cameraSelection,
                        connection: model.cameraConnection,
                        camera: model.cameraState,
                        canStart: model.canStartCamera,
                        canStop: model.canStopCamera,
                        picture: model.cameraPlayback,
                        select: { model.cameraSelection = $0 },
                        start: model.startRemoteCamera,
                        stop: model.stopRemoteCamera
                    )
                } else if model.area == .findDevice {
                    FindDeviceScreen(
                        peers: model.findPeers,
                        playingHere: model.findPlaying,
                        play: model.playFind,
                        stopRemote: model.stopRemoteFind,
                        stopHere: model.stopLocalFind
                    )
                } else if model.area == .remoteAudio {
                    RemoteAudioView(
                        phones: model.audioPhones,
                        selection: model.audioSelection,
                        connection: model.audioConnection,
                        microphone: model.microphoneState,
                        level: model.microphoneLevel,
                        canStart: model.canStartAudio,
                        canStop: model.canStopAudio,
                        select: { model.audioSelection = $0 },
                        start: model.startRemoteAudio,
                        stop: model.stopRemoteAudio
                    )
                } else if model.area == .device {
                    DeviceScreen(localName: model.deviceName, local: model.localDevice, peers: model.deviceRows, caption: "This Mac")
                } else {
                    SharedPointerView(
                        peers: model.pointerComputers.map { PointerComputer(id: $0.deviceId, name: $0.deviceName) },
                        enabled: $model.sharedPointerEnabled,
                        keyboard: $model.sharedKeyboardEnabled,
                        target: model.pointerTarget,
                        neighborIDs: Set(model.pointerNeighbors.map(\.id)),
                        announced: model.pointerAnnounced,
                        away: model.pointerAway,
                        needsAccessibility: model.pointerNeedsAccessibility,
                        refresh: model.refresh,
                        select: model.selectPointer,
                        appear: model.syncPointer
                    )
                }
            }
            if model.menuOpen {
                Color.black.opacity(0.35)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onTapGesture { closeMenu() }
                    .transition(.opacity)
                areaDrawer
                    .frame(width: 280)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .transition(.move(edge: .leading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            model.bindDesktop { key, agree in
                desktop.setIdentity(publicKey: key, agree: agree)
            }
            desktop.setComputers(desktopComputers)
            model.bindPointerInput { code, down, modifiers in
                if code == KeyModifiers.language {
                    if down { DesktopControl.selectNextLanguage() }
                    return
                }
                if !AXIsProcessTrusted() {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    return
                }
                DesktopControl.key(code: CGKeyCode(code), down: down, flags: KeyModifiers.eventFlags(modifiers))
            }
        }
        .onChange(of: model.devices) { _, _ in
            desktop.setComputers(desktopComputers)
        }
        .task { model.start() }
        .sheet(item: $model.pairingPrompt) { prompt in
            PairingSheet(prompt: prompt, allow: model.allowPairing, reject: model.rejectPairing)
        }
        .sheet(item: $model.incomingOffer) { offer in
            IncomingSheet(
                offer: offer,
                directory: model.saveDirectory,
                accept: model.acceptIncoming,
                decline: model.declineIncoming,
                chooseFolder: { model.choosingFolder = true }
            )
        }
        .fileImporter(isPresented: $model.importing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                model.send(urls: urls)
            }
        }
        .fileImporter(isPresented: $model.choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                _ = url.startAccessingSecurityScopedResource()
                model.chooseSaveDirectory(url)
            }
        }
    }

    private var showsSplit: Bool {
        !model.settingsOpen && model.plannedFeature == nil
    }

    private var paneTitle: String {
        if model.settingsOpen { return "Settings" }
        if let feature = model.plannedFeature { return feature.title }
        return model.area.rawValue
    }

    private var header: some View {
        Group {
            if showsSplit {
                HStack(spacing: 0) {
                    HStack(spacing: 12) {
                        menuButton
                        Text("Nexus")
                            .font(.headline)
                    }
                    .padding(.leading, 12)
                    .frame(width: 300, alignment: .leading)
                    paneTitleBar
                }
            } else {
                ZStack {
                    Text(paneTitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 12) {
                        menuButton
                        Text("Nexus")
                            .font(.headline)
                        Spacer()
                        settingsButton
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .padding(.vertical, 10)
    }

    private var paneTitleBar: some View {
        ZStack {
            Text(paneTitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack {
                Spacer()
                settingsButton
            }
            .padding(.trailing, 12)
        }
        .frame(maxWidth: .infinity)
    }

    private var menuButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { model.menuOpen = true }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 24, weight: .semibold))
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel("Menu")
    }

    private var settingsButton: some View {
        Button {
            model.settingsOpen.toggle()
        } label: {
            Image(systemName: model.settingsOpen ? "gearshape.fill" : "gearshape")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }

    private var areaDrawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Nexus")
                    .font(.title2.bold())
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                ForEach(AppArea.allCases) { area in
                    featureButton(title: area.rawValue, symbol: areaIcon(area), selected: model.plannedFeature == nil && model.area == area) {
                        model.selectArea(area)
                    }
                }
                ForEach(PlannedFeature.all) { feature in
                    featureButton(title: feature.menuTitle, symbol: feature.symbol, selected: model.plannedFeature == feature) {
                        model.selectPlanned(feature)
                    }
                }
            }
        }
    }

    private func featureButton(title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            closeMenu()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .frame(width: 24)
                Text(title)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func areaIcon(_ area: AppArea) -> String {
        switch area {
        case .devices:
            return "checkmark.shield"
        case .fileTransfer:
            return "arrow.left.arrow.right"
        case .remoteDesktop:
            return "display"
        case .clipboardSync:
            return "doc.on.clipboard"
        case .sharedPointer:
            return "cursorarrow.motionlines"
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

    private func closeMenu() {
        withAnimation(.easeInOut(duration: 0.22)) { model.menuOpen = false }
    }

    private var desktopComputers: [DesktopComputer] {
        model.devices.filter { $0.trust == .trusted }.map { device in
            DesktopComputer(
                id: device.deviceId,
                name: device.deviceName,
                host: device.lanService?.host ?? "",
                online: device.online,
                phone: device.platform == .ios || device.platform == .android
            )
        }
    }
}

private struct PlannedFeatureView: View {
    let feature: PlannedFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Not working")
                .foregroundStyle(.secondary)
            Text(feature.summary)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Devices are found on Wi-Fi, Ethernet, and mesh networks such as Tailscale.")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Launch at login", isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)
                    Text("Nexus opens when you sign in to this Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let note = model.launchAtLoginNote {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Save folder")
                        .font(.headline)
                    Text(model.saveDirectory.path)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Button("Choose folder") { model.choosingFolder = true }
                    Text("Incoming files are saved here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .frame(maxWidth: 560, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct PairingSheet: View {
    let prompt: PairingPrompt
    let allow: () -> Void
    let reject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(prompt.deviceName) wants to connect")
                .font(.title2.bold())
            Text("\(prompt.platform) · \(prompt.fingerprintHex.prefix(16))")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
            Text("Allow this computer only if you recognize it. Trust is tied to its key, not its name. Allow asks for Touch ID or your password.")
            HStack {
                Spacer()
                Button("Reject", role: .cancel, action: reject)
                    .keyboardShortcut(.cancelAction)
                Button("Allow", action: allow)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

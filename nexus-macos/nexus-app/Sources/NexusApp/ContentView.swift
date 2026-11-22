import AppKit
import ApplicationServices
import NexusActivityHandoff
import NexusCalendar
import NexusCalls
import NexusContacts
import NexusDeviceControl
import NexusMediaStreaming
import NexusMessages
import NexusNotifications
import NexusPhotoLibrary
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
import NexusVirtualDisplay
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var desktop: DesktopController
    let virtualDisplay: VirtualDisplayController

    @State private var plannedExpanded = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: Self.sidebarMinWidth, ideal: 220, max: 300)
        } detail: {
            detail
                .navigationTitle(LocalizedStringKey(paneTitle))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.dismissStatus, model.clearStatus)
        .onAppear {
            model.bindDesktop { key, agree in
                desktop.setIdentity(publicKey: key, agree: agree)
                virtualDisplay.desktop.setIdentity(publicKey: key, agree: agree)
                for controller in [desktop, virtualDisplay.desktop] {
                    controller.presence = { model.presenceID() }
                    controller.resolve = { model.resolvePresence($0) }
                }
            }
            desktop.setComputers(desktopComputers)
            virtualDisplay.desktop.setComputers(desktopComputers)
            // Screen sharing and the virtual display listen on the same port.
            desktop.onWillShare = { [virtualDisplay] in virtualDisplay.stop() }
            virtualDisplay.desktop.onWillShare = { [desktop] in desktop.stopSharing() }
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
        .onChange(of: model.trusted) { _, records in
            let ids = Set(records.filter { $0.state == .trusted }.map(\.deviceId))
            desktop.setTrusted(ids)
            virtualDisplay.desktop.setTrusted(ids)
        }
        .onChange(of: model.devices) { _, _ in
            desktop.setComputers(desktopComputers)
            virtualDisplay.desktop.setComputers(desktopComputers)
        }
        .task { model.start() }
        .sheet(item: $model.pairingPrompt) { prompt in
            PairingSheet(prompt: prompt, allow: model.allowPairing, reject: model.rejectPairing)
        }
        .sheet(item: $model.pairingCode) { notice in
            PairingCodeSheet(notice: notice, close: model.dismissPairingCode)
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

    private var paneTitle: String {
        if let feature = model.plannedFeature { return feature.title }
        return model.area.rawValue
    }

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: { model.plannedFeature.map(SidebarItem.planned) ?? .area(model.area) },
            set: { item in
                switch item {
                case .area(let area): model.selectArea(area)
                case .planned(let feature): model.selectPlanned(feature)
                case nil: break
                }
            }
        )
    }

    private var waitingCount: Int {
        model.devices.filter { $0.trust == .unknown }.count
    }

    private var sidebar: some View {
        List(selection: selection) {
            Section("Devices") {
                areaRow(.devices, badge: waitingCount)
                areaRow(.device)
                areaRow(.findDevice)
                areaRow(.remoteControl)
            }
            Section("Share") {
                areaRow(.fileTransfer)
                areaRow(.clipboardSync)
                areaRow(.handoff)
                areaRow(.remoteDesktop)
                areaRow(.virtualDisplay)
                areaRow(.sharedPointer)
                areaRow(.mediaStreaming)
            }
            Section("Phone") {
                areaRow(.remoteCamera)
                areaRow(.remoteAudio)
                areaRow(.photos)
                areaRow(.contacts)
                areaRow(.calendar)
                areaRow(.callsMessages)
                areaRow(.notifications)
            }
            if !PlannedFeature.all.isEmpty {
            Section("Coming later", isExpanded: $plannedExpanded) {
                ForEach(PlannedFeature.all) { feature in
                    Label {
                        Text(feature.title)
                            .foregroundStyle(.secondary)
                    } icon: {
                        SidebarIcon(symbol: feature.symbol, color: .gray)
                    }
                    .tag(SidebarItem.planned(feature))
                }
            }
            }
            Section {
                areaRow(.settings)
            }
        }
        .listStyle(.sidebar)
        // While the column slides open it starts narrow. A fixed minimum keeps the rows
        // at full width and lets the column clip them, instead of squeezing them.
        .frame(minWidth: Self.sidebarMinWidth)
    }

    private static let sidebarMinWidth: CGFloat = 190

    /// The badge goes on before the tag: a tag under another modifier is lost to the list selection.
    private func areaRow(_ area: AppArea, badge: Int = 0) -> some View {
        Label {
            Text(LocalizedStringKey(area.rawValue))
        } icon: {
            SidebarIcon(symbol: areaIcon(area), color: areaColor(area))
        }
        .badge(badge)
            .tag(SidebarItem.area(area))
    }

    @ViewBuilder
    private var detail: some View {
        if let feature = model.plannedFeature {
            PlannedFeatureView(feature: feature)
        } else {
            switch model.area {
            case .devices:
                DevicesScreen(
                    devices: model.devices,
                    trusted: model.trusted,
                    statusMessage: model.statusMessage,
                    trusting: model.trusting,
                    trust: model.trustDevice,
                    removeTrusted: model.removeTrusted,
                    blockTrusted: model.blockTrusted,
                    presenceLabels: presenceLabels
                )
            case .remoteControl:
                RemoteControlScreen(model: hub.remote, phones: hub.peers(FeatureName.deviceControl, phonesOnly: true))
            case .handoff:
                HandoffScreen(peers: hub.peers(FeatureName.handoff), model: hub.handoff) { message, peer in
                    hub.send(message, to: peer.id)
                }
            case .mediaStreaming:
                MediaStreamingScreen(phones: hub.peers(FeatureName.mediaStreaming, phonesOnly: true), model: hub.streaming)
            case .photos:
                PhotoBrowserScreen(phones: hub.peers(FeatureName.photos, phonesOnly: true), model: hub.photos)
            case .contacts:
                ContactsScreen(
                    phones: hub.peers(FeatureName.contacts, phonesOnly: true),
                    model: hub.contacts,
                    call: { number, name in hub.dial(number, name: name) },
                    message: { number in
                        hub.messages.to = number
                        model.selectArea(.callsMessages)
                    }
                )
            case .calendar:
                CalendarScreen(phones: hub.peers(FeatureName.calendar, phonesOnly: true), model: hub.calendar)
            case .callsMessages:
                CallsMessagesPage(hub: hub)
            case .notifications:
                NotificationsScreen(model: hub.notifications)
            case .fileTransfer:
                FileTransferScreen(
                    section: $model.section,
                    devices: model.devices,
                    selectedID: $model.selectedID,
                    logs: model.logs,
                    verbose: Binding(get: { model.verboseLogs }, set: { model.setVerbose($0) }),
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
            case .remoteDesktop:
                RemoteDesktopView(desktop: desktop, identity: { model.localIdentity() })
            case .virtualDisplay:
                VirtualDisplayView(model: virtualDisplay, identity: { model.localIdentity() })
            case .clipboardSync:
                ClipboardSyncView(
                    peers: model.devices.filter { $0.trust == .trusted }.map { ClipboardPeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform) },
                    enabled: $model.clipboardEnabled,
                    history: model.clipboardHistory,
                    status: model.statusMessage,
                    refresh: model.refresh,
                    copy: model.copyClipboardItem,
                    appear: model.syncClipboardWatch
                )
            case .remoteCamera:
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
            case .findDevice:
                FindDeviceScreen(
                    peers: model.findPeers,
                    playingHere: model.findPlaying,
                    play: model.playFind,
                    stopRemote: model.stopRemoteFind,
                    stopHere: model.stopLocalFind
                )
            case .remoteAudio:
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
                    stop: model.stopRemoteAudio,
                    driver: model.microphoneDriver,
                    installingDriver: model.installingMicrophoneDriver,
                    driverError: model.microphoneDriverError,
                    installDriver: model.installMicrophoneDriver
                )
                .onAppear { model.microphoneDriver = MicrophoneDriver.currentStatus() }
            case .settings:
                SettingsView(model: model)
            case .device:
                DeviceScreen(localName: model.deviceName, local: model.localDevice, peers: model.deviceRows, caption: String(localized: "This Mac"))
            case .sharedPointer:
                SharedPointerView(
                    peers: model.pointerComputers.map { PointerComputer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform) },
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
    }

    private func areaColor(_ area: AppArea) -> Color {
        switch area {
        case .devices: return .green
        case .device: return .gray
        case .findDevice: return .orange
        case .fileTransfer: return .blue
        case .clipboardSync: return .teal
        case .remoteDesktop: return .indigo
        case .virtualDisplay: return .teal
        case .sharedPointer: return .purple
        case .remoteCamera: return .pink
        case .remoteAudio: return .red
        case .remoteControl: return .indigo
        case .handoff: return .blue
        case .mediaStreaming: return .pink
        case .photos: return .orange
        case .contacts: return .brown
        case .calendar: return .red
        case .callsMessages: return .green
        case .notifications: return .red
        case .settings: return .gray
        }
    }

    private func areaIcon(_ area: AppArea) -> String {
        switch area {
        case .devices:
            return "checkmark.shield.fill"
        case .fileTransfer:
            return "arrow.left.arrow.right"
        case .remoteDesktop:
            return "display"
        case .virtualDisplay:
            return "rectangle.on.rectangle"
        case .clipboardSync:
            return "doc.on.clipboard.fill"
        case .sharedPointer:
            return "cursorarrow.motionlines"
        case .remoteCamera:
            return "camera.fill"
        case .remoteAudio:
            return "mic.fill"
        case .findDevice:
            return "speaker.wave.3.fill"
        case .device:
            return "info"
        case .remoteControl:
            return "av.remote.fill"
        case .handoff:
            return "arrow.up.forward.app.fill"
        case .mediaStreaming:
            return "hifispeaker.fill"
        case .photos:
            return "photo.on.rectangle"
        case .contacts:
            return "person.crop.circle.fill"
        case .calendar:
            return "calendar"
        case .callsMessages:
            return "phone.fill"
        case .notifications:
            return "bell.badge.fill"
        case .settings:
            return "gearshape.fill"
        }
    }

    private var hub: FeatureHub { model.features }

    private var presenceLabels: [UUID: String] {
        var labels: [UUID: String] = [:]
        for record in model.trusted {
            if let label = hub.presence.label(for: record.deviceId) { labels[record.deviceId] = label }
        }
        return labels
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

/// A white symbol on a small coloured tile, as in System Settings.
private struct SidebarIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// One row of the window sidebar: a working page or a planned one.
enum SidebarItem: Hashable {
    case area(AppArea)
    case planned(PlannedFeature)
}

private struct PlannedFeatureView: View {
    let feature: PlannedFeature

    var body: some View {
        ContentUnavailableView {
            Label(feature.title, systemImage: feature.symbol)
        } description: {
            Text(feature.summary)
            Text("Not built yet.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            if !prompt.code.isEmpty {
                PairingCodeText(code: prompt.code)
                Text("\(prompt.deviceName) shows a code too. Allow only if both codes match: another device on this network can take the same name. Allow asks for Touch ID or your password.")
            } else {
                Text("Allow this computer only if you recognize it. Trust is tied to its key, not its name. Allow asks for Touch ID or your password.")
            }
            Text("\(prompt.platform) · \(prompt.fingerprintHex.prefix(16))")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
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

/// The six pairing digits, large enough to read across a desk.
private struct PairingCodeText: View {
    let code: String

    var body: some View {
        Text(code)
            .font(.system(size: 40, weight: .semibold, design: .monospaced))
            .textSelection(.enabled)
            .accessibilityLabel(Text("Pairing code \(code)"))
    }
}

/// Shown on this Mac while the device it asked to pair decides.
private struct PairingCodeSheet: View {
    let notice: PairingCodeNotice
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pairing with \(notice.deviceName)")
                .font(.title2.bold())
            PairingCodeText(code: notice.code)
            Text("Check that \(notice.deviceName) shows the same code, then allow it there. If the codes differ, reject it there: another device is answering in its place.")
            HStack {
                Spacer()
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

/// Calls and messages through a trusted phone, on one page.
private struct CallsMessagesPage: View {
    @ObservedObject var hub: FeatureHub

    var body: some View {
        let phones = hub.peers(FeatureName.calls, phonesOnly: true)
        Form {
            CallsSection(phones: phones, model: hub.calls, phone: $hub.callPhone) { dial, phone in
                hub.send(dial, to: phone.id)
                hub.calls.dialed(dial, on: phone.name)
            }
            MessagesSection(
                phone: hub.peers(FeatureName.messages, phonesOnly: true).first { $0.id == hub.callPhone } ?? hub.peers(FeatureName.messages, phonesOnly: true).first,
                model: hub.messages
            ) { compose, phone in
                hub.send(compose, to: phone.id)
            }
        }
        .formStyle(.grouped)
    }
}

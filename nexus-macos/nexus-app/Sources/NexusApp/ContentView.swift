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
import NexusPhoneHeadset
import NexusPhotoLibrary
import NexusQuietMode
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
import NexusWeb
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var desktop: DesktopController
    let virtualDisplay: VirtualDisplayController
    @ObservedObject private var window = MainWindowShown.shared

    @State private var plannedExpanded = false
    /// The tab each section showed last, so a section opens where it was left.
    @State private var lastArea: [AppSection: AppArea] = [:]
    /// The launch animation over the window, only for the first window of a launch by hand.
    @State private var splashing = MainWindow.splashDue
    /// Nexus Web opens as its own page above Settings, not inside them.
    @State private var webOpen = false

    var body: some View {
        Group {
            if window.shown {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(Self.sidebarWidth)
                } detail: {
                    detail
                        .navigationTitle(splashing ? "" : paneTitle)
                        .toolbar { deviceMenu }
                }
            } else {
                // The window is closed or in the Dock: no pages to rebuild on every model change.
                Color.clear
            }
        }
        .overlay {
            if splashing && window.shown {
                SplashView { splashing = false }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.dismissStatus, model.clearStatus)
        .onAppear {
            if !MainWindow.takeSplash() { splashing = false }
            model.desktopBusy = { [desktop, virtualDisplay] in
                desktop.sharing || desktop.viewing || virtualDisplay.desktop.sharing || virtualDisplay.desktop.viewing
            }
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
        .onChange(of: model.area) { _, _ in webOpen = false }
        .onChange(of: model.trusted) { _, records in
            let ids = Set(records.filter { $0.state == .trusted }.map(\.deviceId))
            desktop.setTrusted(ids)
            virtualDisplay.desktop.setTrusted(ids)
        }
        .onChange(of: model.devices) { _, _ in
            desktop.setComputers(desktopComputers)
            virtualDisplay.desktop.setComputers(desktopComputers)
        }
        .task {
            // Let the splash's title-bar chrome attach first. Starting the core can block the main
            // thread on a Keychain prompt, and the title bar would then stay visible over the splash.
            try? await Task.sleep(for: .milliseconds(60))
            model.start()
        }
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
        .fileImporter(isPresented: $model.choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                _ = url.startAccessingSecurityScopedResource()
                model.chooseSaveDirectory(url)
            }
        }
    }

    private var section: AppSection { AppSection.of(model.area) }
    private var tabs: [AppSection.Tab] { model.pageVisibility.tabs(in: section) }

    private var paneTitle: String {
        if webOpen { return "Nexus Web" }
        if let feature = model.plannedFeature { return feature.title }
        if section == .devices, let id = model.deviceDetail, let record = model.trusted.first(where: { $0.deviceId == id }) {
            return record.deviceName
        }
        return String(localized: String.LocalizationValue(section.rawValue))
    }

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: {
                if webOpen { return .web }
                if let feature = model.plannedFeature { return .planned(feature) }
                if section == .devices, let id = model.deviceDetail { return .device(id) }
                return .section(section)
            },
            set: { item in
                switch item {
                case .section(let value): open(value)
                case .device(let id):
                    webOpen = false
                    model.openDevice(id)
                case .planned(let feature):
                    webOpen = false
                    model.selectPlanned(feature)
                case .web:
                    webOpen = true
                case nil: break
                }
            }
        )
    }

    private func open(_ value: AppSection) {
        webOpen = false
        if value == section, model.deviceDetail == nil, model.plannedFeature == nil { return }
        guard let first = model.pageVisibility.tabs(in: value).first?.areas.first else { return }
        if let remembered = lastArea[value], model.pageVisibility.shows(remembered) {
            model.selectArea(remembered)
        } else {
            model.selectArea(first)
        }
    }

    private func show(_ area: AppArea) {
        lastArea[AppSection.of(area)] = area
        model.selectArea(area)
    }

    private var waitingCount: Int {
        model.devices.filter { $0.trust == .unknown }.count
    }

    private var myDevices: [TrustedDeviceRecord] {
        model.trusted.filter { $0.state == .trusted }
    }

    /// The window sidebar. Its rows are plain SwiftUI, not a `List`: in a window AppKit widens the column
    /// frame by frame when the sidebar opens or closes, and a list's row highlight and row text are
    /// separate AppKit views that move a frame apart, so the sidebar looked squashed. Here the highlight
    /// and the text are one view. The content keeps its width and is pinned to the column's trailing
    /// edge, so it slides in and out with that edge.
    /// Settings sits pinned at the bottom of the sidebar, outside the scrolling list, as on Windows and Linux.
    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarList
            sidebarRow(.web) {
                HStack {
                    Label {
                        Text("Nexus Web")
                    } icon: {
                        SidebarIcon(symbol: "globe", color: .blue)
                    }
                    Spacer(minLength: 4)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            sectionRow(.settings)
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 10)
        }
        .frame(width: Self.sidebarWidth)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
        .clipped()
    }

    private var sidebarList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(AppSection.allCases.filter { $0 != .settings && model.pageVisibility.shows($0) }, id: \.self) { value in
                    sectionRow(value, badge: value == .devices ? waitingCount : 0)
                }
                if !myDevices.isEmpty {
                    sidebarHeader("My devices")
                    ForEach(myDevices) { record in
                        let online = model.devices.contains { $0.deviceId == record.deviceId && $0.online }
                        sidebarRow(.device(record.deviceId)) {
                            HStack(spacing: 8) {
                                Label {
                                    Text(record.deviceName)
                                        .lineLimit(1)
                                } icon: {
                                    PlatformMark(record.platform, isIPad: model.isIPad(record))
                                        .frame(width: 16, height: 16)
                                        .overlay(alignment: .bottomTrailing) {
                                            StatusDot(online: online)
                                                .scaleEffect(0.8)
                                                .offset(x: 3, y: 3)
                                        }
                                }
                                Spacer(minLength: 4)
                                if let percent = model.deviceDetails[record.deviceId]?.percent {
                                    Text(verbatim: "\(percent)%")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if !PlannedFeature.all.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { plannedExpanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Coming later")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .rotationEffect(.degrees(plannedExpanded ? 90 : 0))
                            Spacer()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 12)
                        .padding(.bottom, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if plannedExpanded {
                        ForEach(PlannedFeature.all) { feature in
                            sidebarRow(.planned(feature)) {
                                Label {
                                    Text(feature.title)
                                        .foregroundStyle(.secondary)
                                } icon: {
                                    SidebarIcon(symbol: feature.symbol, color: .gray)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, Self.toolbarHeight + 6)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
        // Left to itself the scroll view put the rows a whole toolbar lower than a sidebar list does.
        // It runs to the top of the window instead, and the rows start just under the toolbar.
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxHeight: .infinity)
    }

    private func sidebarHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 12)
            .padding(.bottom, 2)
    }

    /// One sidebar row: a button with the selection drawn behind it in the same view.
    private func sidebarRow<Content: View>(_ item: SidebarItem, @ViewBuilder content: () -> Content) -> some View {
        let selected = selection.wrappedValue == item
        return Button {
            selection.wrappedValue = item
        } label: {
            content()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(selected ? Color.primary.opacity(0.11) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The sidebar has one width; it cannot be dragged. The rows are laid out at it even while the
    /// column animates open or shut, so they slide with the column's edge instead of squeezing.
    private static let sidebarWidth: CGFloat = 300
    /// The unified toolbar of the main window.
    private static let toolbarHeight: CGFloat = 52

    /// A section row, with the count of waiting devices on Devices.
    private func sectionRow(_ value: AppSection, badge: Int = 0) -> some View {
        sidebarRow(.section(value)) {
            HStack {
                Label {
                    Text(LocalizedStringKey(value.rawValue))
                } icon: {
                    SidebarIcon(symbol: value.symbol, color: value.color)
                }
                Spacer(minLength: 4)
                if badge > 0 {
                    Text(verbatim: "\(badge)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The section's tabs as a segmented control at the top of the page. The toolbar keeps only the title and
    /// the device menu: on macOS 26 two toolbar controls side by side run into one another in a narrow window.
    @ViewBuilder
    private var sectionTabs: some View {
        if model.plannedFeature == nil, tabs.count > 1 {
            Picker("Page", selection: Binding(
                get: { tabs.first { $0.areas.contains(model.area) }?.title ?? "" },
                set: { title in
                    guard let tab = tabs.first(where: { $0.title == title }), let first = tab.areas.first else { return }
                    if let remembered = lastInner[title], tab.areas.contains(remembered) {
                        show(remembered)
                    } else {
                        show(first)
                    }
                }
            )) {
                ForEach(tabs, id: \.title) { tab in
                    Text(LocalizedStringKey(tab.title)).tag(tab.title)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .controlSize(.large)
            .padding(.top, 12)
            .padding(.horizontal, 16)
        }
    }

    /// The device menu at the right of the toolbar: one choice for every tab of the section.
    @ToolbarContentBuilder
    private var deviceMenu: some ToolbarContent {
        if let choices = targetChoices, !choices.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Device", selection: Binding(
                        get: { target?.deviceId },
                        set: { if let id = $0 { model.sectionTargets[section.rawValue] = id } }
                    )) {
                        ForEach(choices) { device in
                            Text(device.deviceName)
                                .tag(Optional(device.deviceId))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    if let target {
                        HStack(spacing: 7) {
                            DeviceTileIcon(platform: target.platform, size: 20, online: nil, isIPad: model.isIPad(target))
                            Text(target.deviceName)
                                .lineLimit(1)
                        }
                    }
                }
                .menuIndicator(.visible)
                .fixedSize()
                .help("The device this section works with")
            }
        }
    }

    /// The tab inside a tab (Photos, Contacts, Calendar), each one's last choice.
    @State private var lastInner: [String: AppArea] = [:]

    @ViewBuilder
    private func inner(_ content: some View) -> some View {
        if let tab = tabs.first(where: { $0.areas.contains(model.area) }), tab.inner, tab.areas.count > 1 {
            VStack(spacing: 0) {
                Picker("Page", selection: Binding(get: { model.area }, set: { area in
                    lastInner[tab.title] = area
                    show(area)
                })) {
                    ForEach(tab.areas, id: \.self) { area in
                        Text(LocalizedStringKey(area.innerTitle)).tag(area)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.top, 12)
                content
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private var detail: some View {
        if webOpen {
            Form {
                WebSettingsView(model: model.web)
            }
            .formStyle(.grouped)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        } else if let feature = model.plannedFeature {
            PlannedFeatureView(feature: feature)
        } else {
            VStack(spacing: 0) {
                sectionTabs
                inner(page)
            }
                .task(id: "\(model.area.rawValue)|\(target?.deviceId.uuidString ?? "")") { applyTarget() }
        }
    }

    // MARK: The device a section works with

    private func isPhone(_ platform: DevicePlatform) -> Bool { platform == .ios || platform == .android }

    /// The devices online right now: confirmed ones in the order of My devices, then, on the Files page,
    /// the unconfirmed ones nearby that can take files.
    private var onlineChoices: [NearbyDevice] {
        let live = model.devices.filter { $0.online && $0.trust == .trusted }
        var choices = myDevices.compactMap { record in live.first { $0.deviceId == record.deviceId } }
        if model.area == .fileTransfer {
            choices += model.devices.filter { $0.trust == .unknown && $0.canSendFiles }
        }
        return choices
    }

    /// The devices the toolbar menu offers for the open page, or nil when the page works with no single device
    /// (Clipboard syncs with all of them, Notifications come from every phone). Only devices online are offered.
    private var targetChoices: [NearbyDevice]? {
        guard model.plannedFeature == nil else { return nil }
        switch model.area {
        case .clipboardSync, .notifications, .settings, .devices: return nil
        default: break
        }
        switch section {
        case .share: return onlineChoices
        // A phone can be a display of this Mac, so the Display page lists phones as well.
        case .screen: return model.area == .virtualDisplay ? onlineChoices : onlineChoices.filter { !isPhone($0.platform) }
        // iPhone is handled by macOS itself for calls; it stays available only for Phone data.
        case .phone:
            let phoneData = model.area == .photos || model.area == .contacts || model.area == .calendar
            return onlineChoices.filter { phoneData ? isPhone($0.platform) : $0.platform == .android }
        // Media takes phones and the computers that announced they can send their own camera, microphone, or sound.
        case .media: return onlineChoices.filter {
            isPhone($0.platform)
                || $0.capabilities.contains(Capability(rawValue: "camera"))
                || $0.capabilities.contains(Capability(rawValue: "microphone"))
                || $0.capabilities.contains(Capability(rawValue: FeatureName.mediaStreaming))
        }
        case .devices, .settings: return nil
        }
    }

    /// The device picked for this section, or the first one online when none was picked or it went away.
    private var target: NearbyDevice? {
        guard let choices = targetChoices, !choices.isEmpty else { return nil }
        if let id = model.sectionTargets[section.rawValue], let device = choices.first(where: { $0.deviceId == id }) {
            return device
        }
        return choices.first
    }

    /// Only the picked device, for a page that would otherwise list them all.
    private func only<Peer: Identifiable>(_ peers: [Peer]) -> [Peer] where Peer.ID == UUID {
        guard let id = target?.deviceId else {
            // Calls and notifications only work with Android; Phone data handles both platforms.
            let phoneData = model.area == .photos || model.area == .contacts || model.area == .calendar
            return section == .phone && !phoneData ? [] : peers
        }
        return peers.filter { $0.id == id }
    }

    /// Hands the picked device to the open page's own model, so starting, sending, or loading goes to it.
    private func applyTarget() {
        guard let id = target?.deviceId else {
            // Nothing online: the Files page drops the device that went away instead of showing it offline.
            if model.area == .fileTransfer { model.selectedID = nil }
            return
        }
        switch model.area {
        case .fileTransfer: model.selectedID = id
        case .sharedPointer: if model.pointerTarget != id { model.selectPointer(id) }
        case .callsMessages: hub.callPhone = id
        case .remoteCamera, .remoteAudio, .mediaStreaming:
            model.cameraSelection = id
            model.audioSelection = id
            if hub.streaming.playing == nil { hub.streaming.phone = id }
        case .photos: if hub.photos.phone != id { hub.photos.open(id) }
        case .contacts: if hub.contacts.phone != id { hub.contacts.load(from: id) }
        case .calendar: if hub.calendar.phone != id { hub.calendar.load(from: id) }
        default: break
        }
    }

    @ViewBuilder
    private var devicesPage: some View {
        if let id = model.deviceDetail,
           let record = model.trusted.first(where: { $0.deviceId == id && $0.state == .trusted }) {
            deviceDetailPage(id: id, record: record)
        } else {
            DevicesScreen(
                localName: model.deviceName,
                local: model.localDevice,
                devices: model.devices,
                trusted: model.trusted,
                details: model.deviceDetails,
                statusMessage: model.statusMessage,
                trusting: model.trusting,
                findPlayingHere: model.findPlaying,
                presenceLabels: presenceLabels,
                trust: model.trustDevice,
                removeTrusted: model.removeTrusted,
                open: model.openDevice,
                stopFindHere: model.stopLocalFind
            )
        }
    }

    private func deviceDetailPage(id: UUID, record: TrustedDeviceRecord) -> some View {
        DeviceDetailScreen(
            record: record,
            device: model.devices.first { $0.deviceId == id },
            details: model.deviceDetails[id],
            presence: presenceLabels[id],
            hub: hub,
            pageVisibility: model.pageVisibility,
            back: { model.deviceDetail = nil },
            ringing: model.findsOut.contains(id),
            play: { model.playFind(id) },
            stopSound: { model.stopRemoteFind(id) },
            sendFiles: { model.sendFiles(to: id) },
            connectDirect: { model.connectDirect(id) },
            connecting: model.trusting,
            statusMessage: model.statusMessage,
            quality: model.connectionQuality,
            measureConnection: { await model.measureConnection(id) },
            openArea: { area in
                switch area {
                case .remoteCamera: model.cameraSelection = id
                case .remoteAudio: model.audioSelection = id
                case .mediaStreaming: if hub.streaming.playing == nil { hub.streaming.phone = id }
                case .sharedPointer: model.selectPointer(id)
                default: break
                }
                show(area)
            },
            remove: {
                model.deviceDetail = nil
                model.removeTrusted(id)
            },
            block: {
                model.deviceDetail = nil
                model.blockTrusted(id)
            }
        )
    }

    @ViewBuilder
    private var page: some View {
            switch model.area {
            case .devices:
                devicesPage
            case .handoff:
                HandoffScreen(peers: only(hub.peers(FeatureName.handoff)), model: hub.handoff) { message, peer in
                    hub.send(message, to: peer.id)
                }
            case .remoteCamera, .remoteAudio, .mediaStreaming:
                MediaPage(
                    model: model,
                    streaming: hub.streaming,
                    area: model.area,
                    pageVisibility: model.pageVisibility,
                    phone: target.flatMap { device in model.trusted.first { $0.deviceId == device.deviceId } },
                    peerTakesSound: !only(hub.peers(FeatureName.mediaStreaming, phonesOnly: false)).isEmpty
                )
            case .photos:
                PhotoBrowserScreen(phones: only(hub.peers(FeatureName.photos, phonesOnly: true)), model: hub.photos)
            case .contacts:
                ContactsScreen(
                    phones: only(hub.peers(FeatureName.contacts, phonesOnly: true)),
                    model: hub.contacts,
                    call: model.pageVisibility.shows(.callsMessages) ? { number, name in
                        if let id = target?.deviceId { hub.callPhone = id }
                        hub.dial(number, name: name)
                    } : nil,
                    message: model.pageVisibility.shows(.callsMessages) ? { number in
                        if let id = target?.deviceId { hub.callPhone = id }
                        hub.startMessage(to: number)
                        model.selectArea(.callsMessages)
                    } : nil
                )
            case .calendar:
                CalendarScreen(phones: only(hub.peers(FeatureName.calendar, phonesOnly: true)), model: hub.calendar)
            case .callsMessages:
                CallsMessagesPage(hub: hub, only: target?.deviceId)
            case .notifications:
                NotificationsScreen(model: hub.notifications) {
                    Section("Quiet mode") {
                        QuietModeSettings(quiet: hub.quiet)
                    }
                }
            case .fileTransfer:
                FileTransferScreen(
                    devices: model.devices,
                    selectedID: $model.selectedID,
                    startupError: model.startupError,
                    selected: model.selectedDevice,
                    transfers: model.visibleTransfers,
                    dropTargeted: $model.dropTargeted,
                    statusMessage: model.statusMessage,
                    send: model.chooseFilesToSend,
                    paste: model.pasteCopiedFiles,
                    cancel: model.cancel,
                    dismiss: model.dismiss,
                    drop: { model.send(urls: $0) },
                    watchPaste: model.watchFilePaste
                )
            case .remoteDesktop:
                RemoteDesktopView(
                    desktop: desktop,
                    identity: { model.localIdentity() },
                    only: target.map { ($0.deviceId, $0.deviceName) },
                    directSection: AnyView(DirectScreenSection(
                        model: model,
                        desktop: desktop,
                        virtual: false,
                        only: target?.deviceId,
                        open: { desktop.view($0) }
                    ))
                )
            case .virtualDisplay:
                VirtualDisplayView(
                    model: virtualDisplay,
                    identity: { model.localIdentity() },
                    only: target.map { ($0.deviceId, $0.deviceName) },
                    phoneIcon: { id in
                        let record = model.trusted.first { $0.deviceId == id }
                        return AnyView(DeviceTileIcon(
                            platform: record?.platform ?? .ios,
                            size: 30,
                            online: nil,
                            isIPad: record.map { model.isIPad($0) } ?? false
                        ))
                    },
                    directSection: AnyView(DirectScreenSection(
                        model: model,
                        desktop: virtualDisplay.desktop,
                        virtual: true,
                        only: target?.deviceId,
                        open: { virtualDisplay.use($0) }
                    ))
                )
            case .clipboardSync:
                ClipboardSyncView(
                    peers: model.devices.filter { $0.trust == .trusted && hub.permissions.allows(.clipboard, $0.deviceId) }.map { ClipboardPeer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform) },
                    enabled: $model.clipboardEnabled,
                    history: model.clipboardHistory,
                    status: model.statusMessage,
                    copy: model.copyClipboardItem,
                    delete: model.deleteClipboardItem,
                    clear: model.clearClipboardHistory,
                    appear: model.syncClipboardWatch
                )
            case .settings:
                SettingsView(model: model, desktop: desktop, virtualDisplay: virtualDisplay)
            case .sharedPointer:
                SharedPointerView(
                    peers: only(model.pointerComputers.map { PointerComputer(id: $0.deviceId, name: $0.deviceName, platform: $0.platform) }),
                    enabled: $model.sharedPointerEnabled,
                    keyboard: $model.sharedKeyboardEnabled,
                    side: $model.pointerSide,
                    target: model.pointerTarget,
                    neighborIDs: Set(model.pointerNeighbors.map(\.id)),
                    announced: model.pointerAnnounced,
                    away: model.pointerAway,
                    needsAccessibility: model.pointerNeedsAccessibility,
                    select: model.selectPointer,
                    appear: model.syncPointer
                )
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
                phone: device.platform == .ios || device.platform == .android,
                tablet: (device.platform == .ios || device.platform == .android) && device.capabilities.contains(Capability(rawValue: "phone-client")),
                directPort: model.desktopPorts[device.deviceId]
            )
        }
    }
}

/// Starts Nexus Direct from a Screen page for a trusted computer that is
/// nearby over Bluetooth but has no network route yet. Switching pages or
/// changing the chosen device drops the wait and never opens a later answer.
private struct DirectScreenSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject var desktop: DesktopController
    let virtual: Bool
    let only: UUID?
    let open: (DesktopPeer) -> Void
    @State private var pending: UUID?
    @State private var connected: UUID?
    @State private var message: String?

    private var nearby: [NearbyDevice] {
        model.devices.filter { device in
            device.trust == .trusted && device.online && device.transports.contains(.bluetooth) &&
                device.lanService == nil && [.macos, .windows, .linux].contains(device.platform) &&
                (only == nil || device.deviceId == only) &&
                !desktop.peers.contains(where: { $0.id == device.deviceId })
        }
    }

    var body: some View {
        if pending != nil || message != nil || !nearby.isEmpty {
            Section("Nexus Direct") {
                if let pending {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(virtual
                            ? String(localized: "Waiting for the computer to offer itself as a display…")
                            : String(localized: "Waiting for the computer to share its screen…"))
                        Spacer()
                        Button("Cancel") {
                            self.pending = nil
                            connected = nil
                        }
                        .buttonStyle(.borderless)
                    }
                    .task(id: pending) { await wait(for: pending) }
                    .onDisappear {
                        if self.pending == pending {
                            self.pending = nil
                            connected = nil
                        }
                    }
                } else {
                    ForEach(nearby, id: \.deviceId) { device in
                        Button {
                            start(device.deviceId)
                        } label: {
                            Label("Connect to \(device.deviceName)", systemImage: "wifi")
                        }
                        .disabled(model.trusting != nil)
                    }
                    if let message {
                        Text(verbatim: message).foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: only) { _, _ in
                pending = nil
                connected = nil
                message = nil
            }
        }
    }

    private func start(_ id: UUID) {
        guard pending == nil, model.trusting == nil else { return }
        message = nil
        connected = nil
        pending = id
        model.requestDirect(id, then: { peer in
            guard pending == id, peer == id else { return }
            connected = id
        }, failed: {
            guard pending == id else { return }
            pending = nil
            connected = nil
            message = String(localized: "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")
        })
    }

    @MainActor
    private func wait(for id: UUID) async {
        let deadline = ContinuousClock.now + .seconds(140)
        var probeDeadline: ContinuousClock.Instant?
        while !Task.isCancelled && pending == id && .now < deadline {
            if let peer = desktop.peers.first(where: { $0.id == id && (only == nil || only == id) }) {
                pending = nil
                connected = nil
                open(peer)
                return
            }
            let routeReady = connected == id || model.devices.first(where: { $0.deviceId == id })?.lanService != nil
            if routeReady {
                if probeDeadline == nil { probeDeadline = .now + .seconds(12) }
                if let probeDeadline, .now >= probeDeadline { break }
            } else if model.trusting == nil && connected != id {
                break
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard !Task.isCancelled && pending == id else { return }
        pending = nil
        let ready = connected == id || probeDeadline != nil
        connected = nil
        message = ready
            ? String(localized: "Connected. Start screen sharing or Add Display on the computer.")
            : String(localized: "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.")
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

/// One row of the window sidebar: a section, one of my devices, a planned page, or Nexus Web.
enum SidebarItem: Hashable {
    case section(AppSection)
    case device(UUID)
    case planned(PlannedFeature)
    case web
}

private extension AppSection {
    var symbol: String {
        switch self {
        case .devices: return "macbook.and.iphone"
        case .share: return "arrow.left.arrow.right"
        case .screen: return "rectangle.on.rectangle"
        case .phone: return "iphone.gen3.radiowaves.left.and.right"
        case .media: return "play.rectangle.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var color: Color {
        switch self {
        case .devices: return .blue
        case .share: return .green
        case .screen: return .indigo
        case .phone: return .orange
        case .media: return .purple
        case .settings: return .gray
        }
    }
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
    /// The phone picked in the toolbar.
    var only: UUID?

    var body: some View {
        let phone = hub.phonePeer(only)
        Form {
            if let phone {
                phoneSections(phone)
            } else {
                Section {
                    Label("No trusted phone is nearby.", systemImage: "iphone.slash")
                        .foregroundStyle(.secondary)
                }
            }
            PhoneHeadsetView(model: hub.headset)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func phoneSections(_ phone: FeaturePeer) -> some View {
        if !hub.supports(FeatureName.calls, phone: phone.id) {
            Section("Calls") {
                Text("This phone does not share calls. Update Nexus on the phone or turn on Calls in Settings › Share from this phone.")
                    .foregroundStyle(.secondary)
            }
        } else if !hub.permissions.allows(.calls, phone.id) {
            Section("Calls") {
                Text("Calls are off for this phone. Turn on Calls in Nexus › Devices.")
                    .foregroundStyle(.secondary)
            }
        } else if let model = hub.callsModel(for: phone.id) {
            CallsSection(model: model)
                .id("calls-\(phone.id)")
        } else {
            Section("Calls") {
                ProgressView()
                    .controlSize(.small)
            }
        }
        if !hub.supports(FeatureName.messages, phone: phone.id) {
            Section("Messages") {
                Text("This phone does not share messages. Update Nexus on the phone or turn on Messages in Settings › Share from this phone.")
                    .foregroundStyle(.secondary)
            }
        } else if !hub.permissions.allows(.messages, phone.id) {
            Section("Messages") {
                Text("Messages are off for this phone. Turn on Messages in Nexus › Devices.")
                    .foregroundStyle(.secondary)
            }
        } else if let model = hub.messagesModel(for: phone.id) {
            MessagesSection(model: model)
                .id("messages-\(phone.id)")
        } else {
            Section("Messages") {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }
}

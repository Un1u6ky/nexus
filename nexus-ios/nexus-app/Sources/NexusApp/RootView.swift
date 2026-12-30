import SwiftUI
import Combine

struct RootView: View {
    @State private var trackpadPeer: FeaturePeer?
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @State private var windowID = UUID()
    @SceneStorage("Nexus.sidebarCollapsed") private var sidebarCollapsed = false
    @SceneStorage("Nexus.windowArea") private var windowArea = AppArea.devices.rawValue
    @State private var windowRecipient: UUID?
    @State private var windowRemote: UUID?
    @State private var windowMedia: UUID?
    @State private var windowSoundTarget: UUID?
    @State private var windowPhone: UUID?
    @State private var lastTabletPage: [TabletSection: TabletPage] = [:]
    @State private var settingsOpen = false

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var area: AppArea { model.area }
    private var tabletPage: TabletPage { TabletPage(rawValue: windowArea == "Trackpad" ? TabletPage.controls.rawValue : windowArea) ?? .devices }
    private var presentsSharedSheets: Bool { !isPad || model.presentationWindow == windowID }
    private var canPresentShareTarget: Bool {
        presentsSharedSheets && !model.askSaveFolder && model.pairingPrompt == nil
            && model.pairingCode == nil && model.incomingOffer == nil
            && !settingsOpen && !inboxOpen && model.features.composing == nil
    }

    private func selectArea(_ area: AppArea, fromDevice id: UUID? = nil) {
        if isPad, let page = TabletPage(rawValue: area.rawValue) {
            selectTabletPage(page, fromDevice: id)
        } else {
            model.selectArea(area, fromDevice: id)
        }
    }

    private func selectTabletPage(_ page: TabletPage, fromDevice id: UUID? = nil) {
        guard model.pageVisibility.showsTablet(page) else { return }
        if let id {
            switch page.section {
            case .devices: break
            case .share: if page == .files { windowRecipient = id }
            case .screen: break
            case .remote: windowRemote = id
            case .phone: windowPhone = id
            case .media: windowMedia = id
            }
        } else if page.section == .media && tabletPage.section != .media {
            windowMedia = nil
        }
        lastTabletPage[page.section] = page
        windowArea = page.rawValue
    }

    private func selectTabletSection(_ section: TabletSection, fromDevice id: UUID? = nil) {
        let pages = model.pageVisibility.tabletPages(in: section)
        guard let page = lastTabletPage[section].flatMap({ pages.contains($0) ? $0 : nil }) ?? pages.first else { return }
        selectTabletPage(page, fromDevice: id)
    }

    /// What computers sent, behind the bell at the top of every tab.
    @State private var inboxOpen = false
    /// The launch animation over the window, only for the first window of a launch by hand.
    @State private var splashing = AppLaunch.takeSplash()

    var body: some View {
        // The monitor takes the window's place instead of covering it: the tabs come back laid out for the
        // window as it is then, not for the landscape screen a cover left them in.
        ZStack {
            if let peer = model.display.showing, !isPad || model.displayWindow == windowID {
                DisplayFullScreen(display: model.display, peer: peer)
            } else {
                navigation
            }
        }
        .task {
            model.start()
            if isPad {
                model.setWindow(windowID, visible: scenePhase != .background)
                windowSoundTarget = model.features.soundTarget
                reconcileArea()
            }
        }
        .onOpenURL { url in
            if url.scheme == "nexus-focus" {
                model.features.quiet.returnedFromShortcut(url)
                return
            }
            if isPad {
                model.setWindow(windowID, visible: true)
                model.preferWindow(windowID)
                selectArea(.fileTransfer)
            }
            model.acceptShared(url)
        }
        .onDisappear {
            if isPad {
                model.setWindow(windowID, visible: false)
                if model.displayWindow == windowID { model.display.disconnect() }
                if model.trackpadWindow == windowID { model.trackpadWindow = nil }
            }
        }
        .fullScreenCover(item: $trackpadPeer, onDismiss: {
            if model.trackpadWindow == windowID { model.trackpadWindow = nil }
        }) { peer in
            TrackpadScreen(hub: model.features, peer: peer.id) { model.trackpadOpen = $0 }
        }
        .onChange(of: scenePhase) { _, phase in
            if isPad {
                model.setWindow(windowID, visible: phase != .background)
                if phase == .active { model.importSharedLinks() }
                if phase == .background && model.displayWindow == windowID {
                    model.display.disconnect()
                }
            }
        }
        .onChange(of: isPad ? model.pageVisibility.showsTablet(tabletPage) : model.pageVisibility.allows(area)) { _, _ in reconcileArea() }
        .onChange(of: presentsSharedSheets) { _, owns in
            if owns && !model.sharedFiles.isEmpty { selectArea(.fileTransfer) }
        }
        .onChange(of: model.sharedFiles) { _, files in
            if isPad && presentsSharedSheets && !files.isEmpty { selectArea(.fileTransfer) }
        }
        .overlay {
            if splashing {
                SplashView { splashing = false }
                    .transition(.identity)
            }
        }
    }

    private var tabs: some View {
        TabView(selection: tab) {
            page(String(localized: "Devices")) { devicesPage() }
                .tabItem { Label("Devices", systemImage: "checkmark.shield") }
                .tag(AppTab.devices)
            if model.pageVisibility.shows(.share) {
                page(String(localized: "Share")) { sharePage }
                    .tabItem { Label("Share", systemImage: "arrow.up.arrow.down.circle") }
                    .tag(AppTab.share)
            }
            if model.pageVisibility.shows(.media) {
                page(String(localized: "Media")) { mediaPage() }
                    .tabItem { Label("Media", systemImage: "play.rectangle.on.rectangle") }
                    .tag(AppTab.media)
            }
            if model.pageVisibility.shows(.remote) {
                page(String(localized: "Remote")) { remotePage() }
                    .tabItem { Label("Remote", systemImage: "av.remote") }
                    .tag(AppTab.remote)
            }
        }
    }

    private func reconcileArea() {
        if isPad {
            if !model.pageVisibility.showsTablet(tabletPage) {
                selectTabletPage(model.pageVisibility.tabletPages(in: tabletPage.section).first ?? .devices)
            }
        } else if !model.pageVisibility.allows(area) {
            selectArea(model.pageVisibility.entry(for: AppTab(area)) ?? .devices)
        }
    }

    private var navigation: some View {
        Group {
            if isPad { tabletNavigation } else { tabs }
        }
        .sheet(isPresented: $inboxOpen) {
            NavigationStack {
                InboxView(store: model.features.inbox, act: actFromInbox, computersOnly: isPad)
                    .navigationTitle("Notifications")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { inboxOpen = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: composing) { compose in
            MessageComposer(message: compose.message) { model.features.composing = nil }
                .ignoresSafeArea()
        }
        .background {
            // iOS hides its own volume indicator while a volume view is in the window, so it is there
            // only for the moment Nexus mutes the phone or brings its volume back.
            if presentsSharedSheets && model.features.volumeViewNeeded {
                HiddenVolumeView().frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
        .alert("Nexus Direct", isPresented: Binding(
            get: { presentsSharedSheets && model.directConsent != nil },
            set: { if !$0 && model.directConsent != nil { model.decideDirect(false) } }
        ), presenting: model.directConsent) { _ in
            Button("Connect") { model.decideDirect(true) }
            Button("Cancel", role: .cancel) { model.decideDirect(false) }
        } message: { request in
            Text("Allow \(request.name) to connect through Nexus Direct?")
        }
        .sheet(item: sharedBinding($model.directNetwork)) { network in
            DirectNetworkSheet(network: network, model: model)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $settingsOpen) {
            SettingsView(model: model)
        }
        .sheet(item: sharedBinding($model.pairingPrompt)) { prompt in
            PairingSheet(prompt: prompt, allow: model.allowPairing, reject: model.rejectPairing)
        }
        .sheet(item: sharedBinding($model.pairingCode)) { notice in
            PairingCodeSheet(notice: notice, close: model.dismissPairingCode)
        }
        .sheet(isPresented: sharedFlag($model.askSaveFolder)) {
            SaveFolderSheet(choose: model.chooseSaveDirectory, keep: model.keepSaveFolder)
        }
        .sheet(item: sharedBinding($model.incomingOffer)) { offer in
            IncomingSheet(offer: offer, confirmed: model.trusted.contains { $0.deviceId == offer.peerId && $0.state == .trusted }, directory: model.saveDirectory, accept: model.acceptIncoming, decline: model.declineIncoming, chooseDirectory: model.chooseSaveDirectory)
        }
        .sheet(isPresented: Binding(
            get: {
                canPresentShareTarget && !model.sharedLinks.isEmpty && !model.choosingShareTarget
            },
            set: { presented in
                if !presented && canPresentShareTarget && !model.choosingShareTarget {
                    model.discardSharedLinks()
                }
            }
        )) {
            SharedLinkTargetSheet(model: model)
                .onAppear { model.markSharedLinksPresented() }
                .onChange(of: model.sharedLinks) { _, _ in model.markSharedLinksPresented() }
        }
        .sheet(isPresented: Binding(
            get: { canPresentShareTarget && model.choosingShareTarget },
            set: { presented in
                if !presented && canPresentShareTarget { model.discardSharedFiles() }
            }
        )) {
            ShareTargetSheet(model: model) { device in
                if isPad { windowRecipient = device.deviceId }
                model.sendShared(to: device.deviceId)
            }
            .onAppear { model.markSharedFilesPresented() }
            .onChange(of: model.sharedFiles) { _, _ in model.markSharedFilesPresented() }
        }
    }

    private func sharedBinding<Value>(_ binding: Binding<Value?>) -> Binding<Value?> {
        Binding(get: { presentsSharedSheets ? binding.wrappedValue : nil },
                set: { if presentsSharedSheets { binding.wrappedValue = $0 } })
    }

    private func sharedFlag(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { presentsSharedSheets && binding.wrappedValue },
                set: { if presentsSharedSheets { binding.wrappedValue = $0 } })
    }

    private var tabletNavigation: some View {
        GeometryReader { geometry in
            let compact = TabletLayout.compactSidebar(windowWidth: geometry.size.width, collapsed: sidebarCollapsed)
            let landscape = geometry.size.width > geometry.size.height
            HStack(spacing: 0) {
                tabletSidebar(compact: compact, canExpand: !TabletLayout.compactSidebar(windowWidth: geometry.size.width, collapsed: false))
                    .frame(width: TabletLayout.sidebarWidth(compact: compact))
                    .padding(.leading, 10)
                    .padding(.vertical, 8)
                page(String(localized: String.LocalizationValue(tabletPage.section.rawValue))) {
                    tabletWorkspace(landscape: landscape)
                }
                .id(tabletPage.section)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .animation(.easeInOut(duration: 0.25), value: compact)
        }
    }

    private func tabletWorkspace(landscape: Bool) -> some View {
        let pages = model.pageVisibility.tabletPages(in: tabletPage.section)
        return GeometryReader { geometry in
            VStack(spacing: 0) {
                if pages.count > 1 {
                    let selection = Binding(get: { tabletPage }, set: { selectTabletPage($0) })
                    if geometry.size.width < (pages.count > 3 ? 660 : 420) {
                        Picker("Page", selection: selection) {
                            ForEach(pages) { Text(LocalizedStringKey($0.title)).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                    } else {
                        Picker("Page", selection: selection) {
                            ForEach(pages) { Text(LocalizedStringKey($0.title)).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                    }
                }
                if pages.count > 1 {
                    TabView(selection: Binding(get: { tabletPage }, set: { selectTabletPage($0) })) {
                        ForEach(pages) { page in
                            tabletContent(page, landscape: landscape).tag(page)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    tabletContent(tabletPage, landscape: landscape).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func tabletContent(_ page: TabletPage, landscape: Bool) -> some View {
        switch page {
        case .devices: devicesPage(landscape: landscape)
        case .files: filesPage()
        case .clipboard: clipboardPage.modifier(TabletWorkspace(maxWidth: 760))
        case .handoff: shareContent(.links)
        case .desktop: tabletDisplayPage(virtual: false)
        case .display: tabletDisplayPage(virtual: true)
        case .controls:
            remotePage(
                showControls: model.pageVisibility.tabletPageEnabled(.controls),
                showTrackpad: model.pageVisibility.featureEnabled(.trackpad)
            )
        case .notifications:
            InboxView(store: model.features.inbox, act: actFromInbox, reply: model.features.replyToNotification,
                      notificationsOnly: true, hasNotificationPhones: model.features.mobilePeers(FeatureName.notifications).contains { $0.platform == .android },
                      isVisible: tabletPage == .notifications)
        case .calls:
            TabletCallsView(
                phones: Array(Set(model.features.mobilePeers(FeatureName.calls) + model.features.mobilePeers(FeatureName.messages))).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
                selection: $windowPhone,
                callPeers: Set(model.features.mobilePeers(FeatureName.calls).map(\.id)),
                messagePeers: Set(model.features.mobilePeers(FeatureName.messages).map(\.id)),
                history: model.features.tabletCalls,
                call: { id, dial in model.features.sendPhoneRequest(dial, feature: FeatureName.calls, to: id) },
                message: { id, compose in model.features.sendPhoneRequest(compose, feature: FeatureName.messages, to: id) }
            )
        case .phoneData:
            TabletPhoneDataView(
                phones: model.features.mobilePeers,
                selection: $windowPhone,
                replies: model.features.phoneReplies.eraseToAnyPublisher(),
                send: model.features.sendPhoneJSON
            )
        case .sound, .camera, .microphone: mediaPage(tablet: page)
        }
    }

    private func tabletDisplayPage(virtual: Bool) -> some View {
        List {
            DisplaySection(display: model.display, virtual: virtual, use: { peer in
                guard model.display.showing == nil else { return }
                model.displayWindow = windowID
                model.display.use(peer, virtual: virtual)
            })
            DirectDisplaySection(model: model, window: windowID, virtual: virtual)
        }
        .listStyle(.insetGrouped)
    }

    private func tabletSidebar(compact: Bool, canExpand: Bool) -> some View {
        VStack(spacing: 8) {
            HStack {
                if !compact {
                    Text(verbatim: "Nexus")
                        .font(.title2.bold())
                        .lineLimit(1)
                        .transition(.opacity)
                    Spacer(minLength: 0)
                }
                Button {
                    sidebarCollapsed.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.title3)
                        .frame(width: 32, height: 36)
                }
                .accessibilityLabel(compact ? Text("Expand sidebar") : Text("Collapse sidebar"))
                .help(compact ? Text("Expand sidebar") : Text("Collapse sidebar"))
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(!canExpand)
            }
            .padding(.horizontal, compact ? 0 : 8)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(TabletSection.allCases.filter { model.pageVisibility.showsTablet($0) }, id: \.self) { item in
                        sidebarButton(item.title, symbol: item.symbol, compact: compact, selected: tabletPage.section == item) {
                            model.preferWindow(windowID)
                            selectTabletSection(item)
                        }
                        .keyboardShortcut(item.shortcut, modifiers: .command)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)

            sidebarButton("New window", symbol: "plus.rectangle.on.rectangle", compact: compact) {
                openWindow(id: "workspace")
            }
            .keyboardShortcut("n", modifiers: .command)
            sidebarButton("Settings", symbol: "gearshape", compact: compact) {
                settingsOpen = true
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        .padding(8)
        .frame(maxHeight: .infinity)
        .modifier(TabletSidebarSurface())
    }

    private func sidebarButton(_ title: LocalizedStringKey, symbol: String, compact: Bool, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(width: 28)
                if !compact {
                    Text(title)
                        .font(.body.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                        .transition(.opacity)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 13))
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(Text(title))
    }

    private var tab: Binding<AppTab> {
        Binding(
            get: { AppTab(area) },
            set: { tab in
                guard tab != AppTab(area), let entry = model.pageVisibility.entry(for: tab) else { return }
                selectArea(entry)
            }
        )
    }

    private var composing: Binding<ComposeSheet?> {
        Binding(
            get: { presentsSharedSheets ? model.features.composing.map(ComposeSheet.init) : nil },
            set: { if presentsSharedSheets && $0 == nil { model.features.composing = nil } }
        )
    }

    /// A message to write opens its own sheet, so the notifications close first: iOS shows one sheet at a time.
    private func actFromInbox(_ item: InboxItem) {
        guard case .message = item.kind else {
            model.features.act(item)
            return
        }
        inboxOpen = false
        if isPad { model.preferWindow(windowID) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.features.act(item) }
    }

    /// One tab: its own navigation stack, a large title on the same line as the bell and Settings buttons.
    private func page<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .modifier(TabletWorkspace(maxWidth: isPad && (tabletPage.section == .media || tabletPage.section == .screen) ? 900 : 1080))
                .navigationTitle(LocalizedStringKey(title))
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            inboxOpen = true
                        } label: {
                            Image(systemName: "bell")
                                .overlay(alignment: .topTrailing) {
                                    if (isPad ? model.features.inbox.unreadFromComputers : model.features.inbox.unread) > 0 {
                                        Circle()
                                            .fill(.red)
                                            .frame(width: 8, height: 8)
                                            .offset(x: 2, y: -1)
                                    }
                                }
                        }
                        .accessibilityLabel("Notifications")
                        if !isPad {
                            Button {
                                settingsOpen = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("Settings")
                        }
                    }
                }
        }
    }

    private func devicesPage(landscape: Bool = false) -> some View {
        DevicesPage(
            devices: model.devices,
            trusted: model.trusted,
            details: model.deviceDetails,
            localName: model.deviceName,
            local: model.localDevice,
            statusMessage: model.statusMessage,
            trusting: model.trusting,
            trust: { id in
                if isPad { model.preferWindow(windowID) }
                model.trustDevice(id)
            },
            removeTrusted: model.removeTrusted,
            blockTrusted: model.blockTrusted,
            refresh: model.refresh,
            presenceLabels: presenceLabels,
            findPlaying: model.findPlaying,
            findsOut: model.findsOut,
            stopFind: model.stopLocalFind,
            canShare: { id in model.deviceRows.first { $0.id == id }?.shares ?? false },
            play: model.playFind,
            stopSound: model.stopRemoteFind,
            landscape: landscape,
            actions: deviceActions,
            permissions: devicePermissions,
            loadConnection: { id in await model.connectionInfo(id) },
            measureConnection: { id in await model.measureConnection(id) }
        )
    }

    @ViewBuilder
    private func deviceActions(_ record: TrustedDeviceRecord) -> some View {
        let id = record.deviceId
        let peer = model.devices.first { $0.deviceId == id }
        let selected = model.hotspotPeer == id
        if selected || (
            peer?.online == true && peer?.transports.contains(.bluetooth) == true && peer?.lanService == nil) {
            Section {
                Button { model.toggleDirect(id) } label: {
                    if selected {
                        Label("Stop Nexus Direct", systemImage: "xmark.circle")
                    } else {
                        Label("Nexus Direct", systemImage: "wifi")
                    }
                }
                .disabled((model.hotspotPeer != nil && !selected) || model.applePending != nil)
            } footer: {
                if model.applePending == id {
                    Text("Waiting for the other device to allow this connection.")
                } else if selected && peer?.transports.contains(.direct) != true {
                    if HotspotDirect.enabled {
                        Text("Keep Nexus open on both devices and confirm the Wi-Fi connection.")
                    } else {
                        Text("Keep Nexus open on both devices while the Wi-Fi network starts.")
                    }
                } else if let message = model.hotspotMessage {
                    Text(verbatim: message)
                }
            }
        }
        let computer = record.platform != .ios && record.platform != .android
        let visibility = model.pageVisibility
        if isPad {
            let middle: TabletSection = computer ? .screen : .phone
            let mediaAvailable = computer ? visibility.showsTablet(.media) : visibility.showsTablet(.sound)
            if visibility.showsTablet(.files) || visibility.showsTablet(middle) || mediaAvailable {
                HStack(spacing: 8) {
                    if visibility.showsTablet(.files) {
                        Button { selectTabletPage(.files, fromDevice: record.deviceId) } label: {
                            DeviceActionTile(title: "Files", symbol: "square.and.arrow.up")
                        }
                    }
                    if visibility.showsTablet(middle) {
                        Button { selectTabletSection(middle, fromDevice: record.deviceId) } label: {
                            DeviceActionTile(title: middle.title, symbol: middle.symbol)
                        }
                    }
                    if mediaAvailable {
                        Button {
                            if computer {
                                selectTabletSection(.media, fromDevice: record.deviceId)
                            } else {
                                selectTabletPage(.sound, fromDevice: record.deviceId)
                            }
                        } label: {
                            DeviceActionTile(title: "Media", symbol: "play.rectangle")
                        }
                    }
                }
                .buttonStyle(.bordered)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        } else {
            let mediaAvailable = visibility.shows(.media)
            if visibility.shows(.files) || (computer && (visibility.shows(.remote) || mediaAvailable)) {
                HStack(spacing: 8) {
                    if visibility.shows(.files) {
                        Button {
                            selectArea(.fileTransfer, fromDevice: record.deviceId)
                        } label: {
                            DeviceActionTile(title: "Files", symbol: "square.and.arrow.up")
                        }
                    }
                    if computer && visibility.shows(.remote) {
                        Button {
                            selectArea(.remote, fromDevice: record.deviceId)
                        } label: {
                            DeviceActionTile(title: "Remote", symbol: "av.remote")
                        }
                    }
                    if computer && mediaAvailable {
                        Button {
                            selectArea(.remoteCamera, fromDevice: record.deviceId)
                        } label: {
                            DeviceActionTile(title: "Media", symbol: "play.rectangle")
                        }
                    }
                }
                .buttonStyle(.bordered)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
    }

    private func devicePermissions(_ record: TrustedDeviceRecord) -> some View {
        let id = record.deviceId
        return Group {
            Toggle("Shared clipboard", isOn: permission(.clipboard, for: id))
            if isPad && record.platform == .android {
                Toggle("Notifications from this device", isOn: permission(.notifications, for: id))
            }
            if isPad || (record.platform != .ios && record.platform != .android) {
                Toggle("Receive links and text from this device", isOn: permission(.links, for: id))
            }
        }
    }

    private func permission(_ kind: FeatureHub.DevicePermission, for id: UUID) -> Binding<Bool> {
        Binding(get: { model.features.allows(kind, from: id) }, set: { model.features.setPermission(kind, for: id, allowed: $0) })
    }

    private var presenceLabels: [UUID: String] {
        var labels: [UUID: String] = [:]
        for record in model.trusted {
            // "Online" already says a device is there; only Locked or In background add something to it.
            if let label = model.features.presence.label(for: record.deviceId), label != String(localized: "Active") { labels[record.deviceId] = label }
        }
        return labels
    }

    @ViewBuilder
    private var sharePage: some View {
        let pages = model.pageVisibility.sharePages
        if let first = pages.first {
            if pages.count == 1 {
                shareContent(first)
            } else {
                let shown = Binding(
                    get: { SharePage(area).flatMap { pages.contains($0) ? $0 : nil } ?? first },
                    set: { selectArea($0.area) }
                ).animation(.easeInOut(duration: 0.25))
                if isPad {
                    GeometryReader { geometry in
                        shareTabs(pages, shown: shown, compact: geometry.size.width < 420)
                    }
                } else {
                    shareTabs(pages, shown: shown, compact: false)
                }
            }
        }
    }

    private func shareTabs(_ pages: [SharePage], shown: Binding<SharePage>, compact: Bool) -> some View {
        VStack(spacing: 0) {
            if compact {
                Picker("Page", selection: shown) {
                    ForEach(pages) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            } else {
                Picker("Page", selection: shown) {
                    ForEach(pages) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            TabView(selection: shown) {
                ForEach(pages) { shareContent($0).tag($0) }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func shareContent(_ page: SharePage) -> some View {
        switch page {
        case .files:
            filesPage()
        case .clipboard:
            clipboardPage.modifier(TabletWorkspace(maxWidth: 760))
        case .links:
            LinksView(
                computers: model.features.handoffPeers(),
                history: model.features.handoffHistory,
                delete: model.features.deleteHandoff,
                clear: model.features.clearHandoffHistory
            ) { message, peer in
                model.features.sendHandoff(message, to: peer)
            }
            .modifier(TabletWorkspace(maxWidth: 760))
        }
    }

    private func remotePage(showControls: Bool? = nil, showTrackpad: Bool? = nil) -> some View {
        let hub = model.features
        let computers = hub.computers(FeatureName.deviceControl)
        let selected = (isPad ? windowRemote : hub.remoteSelection) ?? computers.first?.id
        let trackpad = model.features.computers(FeatureName.remoteInput).first { $0.id == selected }
        return RemoteScreen(
            computers: computers,
            selection: isPad ? $windowRemote : Binding(get: { hub.remoteSelection }, set: { hub.remoteSelection = $0 }),
            state: selected.flatMap { hub.remoteStates[$0] },
            error: selected.flatMap { hub.remoteError(for: $0) },
            command: { feature, action, value in
                guard let selected, hub.computers(FeatureName.deviceControl).contains(where: { $0.id == selected }) else { return }
                hub.command(feature, action, value, to: selected)
            },
            refresh: { hub.refreshRemote(to: isPad ? windowRemote : nil) },
            trackpad: (showTrackpad ?? model.pageVisibility.shows(.trackpad)) && model.trackpadWindow == nil ? trackpad.map { peer in {
                guard model.trackpadWindow == nil else { return }
                model.trackpadWindow = windowID
                trackpadPeer = peer
            } } : nil,
            showsControls: showControls ?? model.pageVisibility.shows(.remoteControl)
        )
    }

    private func filesPage() -> some View {
        FileTransferView(
            startupError: model.startupError,
            devices: model.devices,
            selectedID: isPad ? $windowRecipient : $model.selectedID,
            refresh: model.refresh,
            statusMessage: $model.statusMessage,
            send: { urls, recipient in model.send(urls: urls, to: recipient) },
            sendDropped: { urls, recipient in model.sendDropped(urls: urls, to: recipient) },
            transfers: model.visibleTransfers,
            cancel: model.cancel,
            dismiss: model.dismiss,
            recent: model.recentTransfers
        )
    }

    private var clipboardPage: some View {
        ClipboardSyncView(
            peerNames: model.clipboardTargets().map(\.deviceName),
            enabled: $model.clipboardEnabled,
            status: model.statusMessage,
            history: model.clipboardHistory,
            paste: model.pasteClipboard,
            copy: model.copyClipboardItem,
            delete: model.deleteClipboardItem,
            clear: model.clearClipboardHistory
        )
    }

    private func mediaPage(tablet: TabletPage? = nil) -> some View {
        let camera = tablet.map { $0 == .camera } ?? model.pageVisibility.shows(.camera)
        let microphone = tablet.map { $0 == .microphone } ?? model.pageVisibility.shows(.microphone)
        let peer = isPad ? windowMedia : model.mediaDevice
        let hub = model.features
        let captureMatches = peer == nil || model.captureDevice == peer
        let soundMatches = peer == nil || hub.soundSource == peer
        return List {
            if camera || microphone {
                Section {
                    if camera {
                        CameraStatusView(
                            detail: captureMatches ? model.cameraDetail : String(localized: "Not connected."),
                            cameraOn: captureMatches && model.cameraOn,
                            connected: captureMatches && model.cameraConnected,
                            stop: { if peer == nil || model.captureDevice == peer { model.stopCamera() } }
                        )
                    }
                    if microphone {
                        AudioStatusView(
                            detail: captureMatches ? model.audioDetail : String(localized: "Not connected."),
                            microphoneOn: captureMatches && model.microphoneOn,
                            connected: captureMatches && model.microphoneConnected,
                            level: model.micLevel,
                            stop: { if peer == nil || model.captureDevice == peer { model.stopMicrophone() } }
                        )
                    }
                } header: {
                    Text(camera && microphone ? LocalizedStringKey("Camera and microphone") : LocalizedStringKey(camera ? "Camera" : "Microphone"))
                }
            }
            if tablet.map({ $0 == .sound }) ?? model.pageVisibility.shows(.sound) {
                Section {
                    MacSoundView(player: hub.sound, matchesDevice: soundMatches) {
                        if peer == nil || hub.soundSource == peer { hub.stopSound() }
                    }
                } header: {
                    Text("Sound")
                }
                PhoneSoundView(
                    computers: hub.soundPeers(including: peer),
                    target: Binding(
                        get: { peer ?? (isPad ? windowSoundTarget : hub.soundTarget) },
                        set: {
                            if isPad {
                                windowSoundTarget = $0
                                if windowMedia != nil { windowMedia = $0 }
                            } else if model.mediaDevice != nil {
                                model.mediaDevice = $0
                            }
                            hub.soundTarget = $0
                        }
                    ),
                    sharedData: PhoneSoundShare.container != nil,
                    sending: model.features.sendingSound,
                    muteWhileSending: Binding(get: { model.features.muteWhileSending }, set: { model.features.muteWhileSending = $0 }),
                    sendingTo: hub.sendingSound ? PhoneSoundShare.target : nil,
                    device: peer,
                    prepareStart: { chosen in hub.prepareSound(to: isPad ? chosen : peer) }
                )
            }
            if tablet == nil && model.pageVisibility.shows(.virtualDisplay) {
                DisplaySection(display: model.display, device: peer, use: { peer in
                    guard model.display.showing == nil else { return }
                    model.displayWindow = windowID
                    model.display.use(peer)
                })
                DirectDisplaySection(model: model, window: windowID, virtual: true, device: peer)
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// Keep the user's request in the window and screen mode that initiated it.
/// Switching tabs or cancelling the wait must never open a viewer later.
private struct DirectDisplaySection: View {
    @ObservedObject var model: AppModel
    let window: UUID
    let virtual: Bool
    var device: UUID?
    @State private var pending: UUID?
    @State private var message: String?

    var body: some View {
        let nearby = model.devices.filter {
            $0.online && $0.trust == .trusted && $0.transports.contains(.bluetooth) &&
                $0.lanService == nil && [.macos, .windows, .linux].contains($0.platform) &&
                (device == nil || device == $0.deviceId)
        }
        if !nearby.isEmpty || pending != nil || message != nil {
            Section("Nexus Direct") {
                if let pending {
                    HStack {
                        ProgressView()
                        Text("Waiting for the computer to share its screen…")
                        Spacer()
                        Button("Cancel") { self.pending = nil }
                            .buttonStyle(.borderless)
                    }
                    .task(id: pending) { await wait(for: pending) }
                    .onDisappear { if self.pending == pending { self.pending = nil } }
                } else {
                    ForEach(nearby, id: \.deviceId) { computer in
                        Button {
                            model.preferWindow(window)
                            message = nil
                            pending = computer.deviceId
                            model.toggleDirect(computer.deviceId)
                        } label: {
                            Label("Connect to \(computer.deviceName)", systemImage: "wifi")
                        }
                        .disabled(model.hotspotPeer != nil || model.applePending != nil)
                    }
                    if let message { Text(verbatim: message).foregroundStyle(.secondary) }
                }
            }
        }
    }

    @MainActor
    private func wait(for id: UUID) async {
        let deadline = ContinuousClock.now + .seconds(140)
        var probeDeadline: ContinuousClock.Instant?
        while !Task.isCancelled && pending == id && .now < deadline {
            guard model.display.showing == nil,
                  model.trusted.contains(where: { $0.deviceId == id && $0.state == .trusted }) else {
                pending = nil
                return
            }
            if let computer = model.devices.first(where: { $0.deviceId == id && $0.online && $0.trust == .trusted }),
               computer.lanService != nil {
                if probeDeadline == nil { probeDeadline = .now + .seconds(12) }
                let candidates = virtual ? model.display.peers : model.display.desktopPeers
                if let peer = candidates.first(where: { $0.id == id && $0.virtual == virtual }),
                   UIApplication.shared.applicationState == .active {
                    pending = nil
                    model.displayWindow = window
                    model.display.use(peer, virtual: virtual)
                    return
                }
                if let probeDeadline, .now >= probeDeadline { break }
            } else if model.hotspotPeer != id && model.applePending != id {
                break
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        guard !Task.isCancelled && pending == id else { return }
        pending = nil
        message = probeDeadline != nil ? String(localized: "Connected. Start screen sharing or Add Display on the computer.")
            : model.hotspotMessage
    }
}

private struct TabletWorkspace: ViewModifier {
    var maxWidth: CGFloat

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
        } else {
            content
        }
    }
}

private struct TabletSidebarSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 24))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }
}

private extension TabletSection {
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    var symbol: String {
        switch self {
        case .devices: "macbook.and.iphone"
        case .share: "arrow.left.arrow.right"
        case .screen: "rectangle.on.rectangle"
        case .phone: "iphone.gen3.radiowaves.left.and.right"
        case .media: "play.rectangle.fill"
        case .remote: "av.remote"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .devices: "1"
        case .share: "2"
        case .screen: "3"
        case .phone: "4"
        case .media: "5"
        case .remote: "6"
        }
    }
}

private struct SharedLinkTargetSheet: View {
    @ObservedObject var model: AppModel
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let link = model.sharedLinks.first {
                    Section {
                        Label {
                            Text(link.url.absoluteString)
                                .textSelection(.enabled)
                        } icon: {
                            Image(systemName: "link")
                        }
                    }
                    Section {
                        let peers = model.features.handoffPeers()
                        if peers.isEmpty {
                            Label("Waiting for a trusted device that can receive this link.", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(peers) { peer in
                            Button {
                                if !model.sendSharedLink(link, to: peer) {
                                    error = String(localized: "The link could not be sent. Try again.")
                                }
                            } label: {
                                Label(peer.name, systemImage: peer.isPhone ? "iphone" : "desktopcomputer")
                            }
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Send to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if !model.discardSharedLinks() {
                            error = String(localized: "The shared link could not be removed.")
                        }
                    }
                }
            }
            .onChange(of: model.sharedLinks.first?.id) { _, _ in error = nil }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ShareTargetSheet: View {
    @ObservedObject var model: AppModel
    var choose: (NearbyDevice) -> Void
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                let devices = model.devices.filter(\.canSendFiles)
                if devices.isEmpty {
                    Label("Waiting for a computer that can receive this file.", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                        .foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    Button {
                        choose(device)
                    } label: {
                        DeviceRow(device: device)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Send to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if !model.discardSharedFiles() {
                            error = String(localized: "The shared files could not be removed.")
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct DeviceActionTile: View {
    var title: LocalizedStringKey
    var symbol: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.subheadline).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
    }
}

/// The local phone, confirmed devices, and links to add or unblock devices.
private struct DevicesPage<Actions: View, Permissions: View>: View {
    var devices: [NearbyDevice]
    var trusted: [TrustedDeviceRecord]
    var details: [UUID: DeviceDetails]
    var localName: String
    var local: DeviceDetails
    var statusMessage: String?
    var trusting: UUID?
    var trust: (UUID) -> Void
    var removeTrusted: (UUID) -> Void
    var blockTrusted: (UUID) -> Void
    var refresh: () -> Void
    var presenceLabels: [UUID: String] = [:]
    var findPlaying = false
    var findsOut: Set<UUID> = []
    var stopFind: () -> Void = {}
    var canShare: (UUID) -> Bool = { _ in false }
    var play: (UUID) -> Void = { _ in }
    var stopSound: (UUID) -> Void = { _ in }
    var landscape = false
    var actions: (TrustedDeviceRecord) -> Actions
    var permissions: (TrustedDeviceRecord) -> Permissions
    var loadConnection: (UUID) async -> DeviceConnectionInfo? = { _ in nil }
    var measureConnection: (UUID) async -> DeviceConnectionInfo? = { _ in nil }

    @State private var selectedInlineDevice: UUID?
    private var selectedRecord: TrustedDeviceRecord? {
        confirmedRecords.first { $0.deviceId == selectedInlineDevice }
    }

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            GeometryReader { geometry in
                let split = TabletLayout.usesDeviceColumns(workspaceWidth: geometry.size.width, landscape: landscape)
                let listWidth = min(360, geometry.size.width * 0.42)
                ZStack(alignment: .trailing) {
                    if selectedRecord == nil || split {
                        deviceList(inline: split && selectedRecord != nil, tablet: true)
                            .frame(width: split && selectedRecord != nil ? listWidth : geometry.size.width)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    if let record = selectedRecord {
                        if split {
                            HStack(spacing: 0) {
                                Divider()
                                detailWithBack(record)
                            }
                            .frame(width: geometry.size.width - listWidth)
                            .frame(maxHeight: .infinity)
                            .background(Color(.systemGroupedBackground))
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        } else {
                            detailWithBack(record)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(.systemGroupedBackground))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .trailing)
                .animation(.easeInOut(duration: 0.3), value: selectedInlineDevice)
            }
            .onChange(of: confirmedRecords.map(\.deviceId)) { _, ids in
                if let selectedInlineDevice, !ids.contains(selectedInlineDevice) {
                    self.selectedInlineDevice = nil
                }
            }
        } else {
            deviceList(inline: false, tablet: false)
        }
    }

    private func detailWithBack(_ record: TrustedDeviceRecord) -> some View {
        detailPage(record, embedded: true)
            .id(record.deviceId)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selectedInlineDevice = nil
                    } label: {
                        Label("Devices", systemImage: "chevron.left")
                    }
                }
            }
    }

    private func deviceList(inline: Bool, tablet: Bool) -> some View {
        List {
            Section {
                EmptyView()
            } header: {
                Text("Connect and manage your devices.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            }
            if findPlaying {
                Section {
                    HStack {
                        Label(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("This iPad is playing a sound.") : LocalizedStringKey("This iPhone is playing a sound."), systemImage: "speaker.wave.3.fill")
                            .symbolEffect(.variableColor.iterative, isActive: true)
                        Spacer()
                        Button("Stop", action: stopFind)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
            }

            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                ThisPhoneRow(name: localName, details: local)
            } header: {
                Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("This iPad") : LocalizedStringKey("This iPhone"))
            }

            Section {
                if confirmedRecords.isEmpty {
                    Text("Confirmed devices can be used from the other tabs.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(confirmedRecords) { record in
                        if tablet {
                            Button { selectedInlineDevice = record.deviceId } label: {
                                confirmedRow(record)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(inline && selectedRecord?.deviceId == record.deviceId ? Color.accentColor.opacity(0.12) : nil)
                            .accessibilityAddTraits(inline && selectedRecord?.deviceId == record.deviceId ? .isSelected : [])
                        } else {
                            NavigationLink {
                                detailPage(record)
                            } label: {
                                confirmedRow(record)
                            }
                        }
                    }
                }
            } header: {
                Text("Confirmed")
            } footer: {
                if !confirmedRecords.isEmpty {
                    Text("Tap a device to see its details, actions, and permissions.")
                }
            }

            Section {
                NavigationLink {
                    AddDevicePage(devices: waitingDevices, trusting: trusting, trust: trust, block: blockTrusted)
                } label: {
                    // The count of devices that wait sits here, not on the Devices tab.
                    LabeledContent {
                        if !waitingDevices.isEmpty {
                            Text(verbatim: "\(waitingDevices.count)")
                                .font(.footnote.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .frame(minWidth: 22, minHeight: 22)
                                .background(Capsule().fill(.red))
                        }
                    } label: {
                        Label {
                            Text("Add device")
                        } icon: {
                            TileIcon(symbol: "plus", color: .green)
                        }
                    }
                }
                NavigationLink {
                    BlockedList(records: blockedRecords, unblock: removeTrusted)
                } label: {
                    LabeledContent {
                        Text(verbatim: "\(blockedRecords.count)")
                    } label: {
                        Label {
                            Text("Blocked")
                        } icon: {
                            TileIcon(symbol: "hand.raised.fill", color: .red)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { refresh() }
    }

    private func confirmedRow(_ record: TrustedDeviceRecord) -> some View {
        let saved = details[record.deviceId]
        let tablet = isTablet(record)
        return DeviceLine(platform: record.platform, name: record.deviceName, detail: reach(record.platform, device(record.deviceId), label: presenceLabels[record.deviceId], isTablet: tablet), online: isOnline(record.deviceId), isTablet: tablet) {
            if let saved {
                BatteryBadge(percent: saved.percent, state: saved.state)
            }
        }
    }

    private func detailPage(_ record: TrustedDeviceRecord, embedded: Bool = false) -> some View {
        let id = record.deviceId
        return DeviceDetailPage(
            name: record.deviceName,
            status: reach(record.platform, device(id), label: presenceLabels[id], isTablet: isTablet(record)),
            online: isOnline(id),
            shares: canShare(id),
            details: details[id],
            mark: { PlatformMark(record.platform, isTablet: isTablet(record)) },
            ringing: findsOut.contains(id),
            play: { play(id) },
            stopSound: { stopSound(id) },
            remove: { removeTrusted(id) },
            block: { blockTrusted(id) },
            actions: { actions(record) },
            permissions: { permissions(record) },
            loadConnection: { await loadConnection(id) },
            measureConnection: { await measureConnection(id) },
            embedded: embedded
        )
    }

    private func isTablet(_ record: TrustedDeviceRecord) -> Bool {
        device(record.deviceId)?.isTablet == true
            || (record.platform == .ios && details[record.deviceId]?.system.hasPrefix("iPadOS") == true)
    }

    private func device(_ id: UUID) -> NearbyDevice? {
        devices.first { $0.deviceId == id }
    }

    private var waitingDevices: [NearbyDevice] {
        devices.filter { $0.trust == .unknown }
    }

    private var confirmedRecords: [TrustedDeviceRecord] {
        trusted.filter { $0.state == .trusted }
    }

    private var blockedRecords: [TrustedDeviceRecord] {
        trusted.filter { $0.state == .blocked }
    }

    private func isOnline(_ id: UUID) -> Bool {
        devices.contains { $0.deviceId == id && $0.online }
    }
}

/// Under the name: what the device is and how it is reached, "Mac · LAN · BLE · Online".
fileprivate func reach(_ platform: DevicePlatform, _ device: NearbyDevice?, label: String? = nil, isTablet: Bool = false) -> String {
    var parts = [platform == .ios && (isTablet || device?.isTablet == true) ? "iPadOS" : platformName(platform)]
    if let device {
        if device.transports.contains(.localNetwork) { parts.append(device.transports.contains(.direct) ? String(localized: "Nexus Direct") : "LAN") }
        if device.transports.contains(.bluetooth) { parts.append("BLE") }
    }
    let online = device?.online == true
    parts.append(online ? String(localized: "Online") : String(localized: "Offline"))
    if online, let label { parts.append(label) }
    return parts.joined(separator: " · ")
}

fileprivate func platformName(_ platform: DevicePlatform) -> String {
    switch platform {
    case .macos: return "Mac"
    case .windows: return "Windows"
    case .linux: return String(localized: "Linux")
    case .ios: return "iOS"
    case .android: return "Android"
    }
}

/// Devices › Add device: the search for new devices on this network, and each device that waits, with Confirm
/// and Block under it. A blocked device moves to Blocked and is not offered here again.
private struct AddDevicePage: View {
    var devices: [NearbyDevice]
    var trusting: UUID?
    var trust: (UUID) -> Void
    var block: (UUID) -> Void

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title3)
                        .foregroundStyle(.green)
                        .symbolEffect(.variableColor.iterative.reversing)
                    Text("Looking for new devices on this network…")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } footer: {
                if devices.isEmpty {
                    Text("Devices on this network that still need confirmation show up here.")
                }
            }

            if !devices.isEmpty {
                Section {
                    ForEach(devices) { device in
                        VStack(alignment: .leading, spacing: 8) {
                            DeviceLine(platform: device.platform, name: device.deviceName, detail: reach(device.platform, device), online: device.online, isTablet: device.isTablet, pending: true) {
                                EmptyView()
                            }
                            HStack(spacing: 8) {
                                if device.canConfirm {
                                    Button(trusting == device.deviceId ? String(localized: "Waiting…") : String(localized: "Confirm")) {
                                        trust(device.deviceId)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(trusting != nil)
                                }
                                Button("Block", role: .destructive) { block(device.deviceId) }
                                    .buttonStyle(.bordered)
                                    .disabled(trusting == device.deviceId)
                            }
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .font(.caption.weight(.medium))
                            .padding(.leading, 44)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Waiting")
                } footer: {
                    Text("Confirm a device here before using it from the other tabs. Only files can go to a device that is not confirmed.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Add device")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: devices.map(\.deviceId))
    }
}

/// Devices › Blocked: blocked devices stay off every tab until they are unblocked here.
private struct BlockedList: View {
    var records: [TrustedDeviceRecord]
    var unblock: (UUID) -> Void

    var body: some View {
        List {
            Section {
                if records.isEmpty {
                    Text("No blocked devices")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(records) { record in
                        // Unblock sits small under the name, as Remove and Block do on Devices, so the name keeps its line.
                        VStack(alignment: .leading, spacing: 8) {
                            DeviceLine(platform: record.platform, name: record.deviceName.isEmpty ? String(localized: "Blocked device") : record.deviceName, detail: platformName(record.platform), online: nil) {
                                EmptyView()
                            }
                            Button("Unblock") { unblock(record.deviceId) }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.mini)
                                .font(.caption.weight(.medium))
                                .padding(.leading, 44)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } footer: {
                Text("Blocked devices stay off the other tabs.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Blocked")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One device in a list: platform icon with an online dot, name, a short line, and its buttons.
private struct DeviceLine<Actions: View>: View {
    let platform: DevicePlatform
    let name: String
    let detail: String
    let online: Bool?
    var isTablet = false
    /// An online device that still waits for confirmation: its dot is orange, not green.
    var pending = false
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            PlatformMark(platform, isTablet: isTablet)
                .frame(width: 24, height: 24)
                .foregroundStyle(.tint)
                .overlay(alignment: .bottomTrailing) {
                    if let online {
                        StatusDot(online: online, pending: pending)
                            .offset(x: 4, y: 4)
                    }
                }
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.vertical, 2)
    }
}

/// A white symbol on a small coloured tile, as in the Settings app.
struct TileIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false

    /// The app's version as the App Store shows it, with the build number when it differs.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? ""
        return build.isEmpty || build == short ? short : "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("This iPad") : LocalizedStringKey("This iPhone")) {
                    TextField("Name", text: $model.nameDraft)
                    Button("Save name") { model.renameDevice(model.nameDraft) }
                        .disabled(model.nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section {
                    Text(model.saveDirectory.lastPathComponent)
                    Button("Choose folder") { choosingFolder = true }
                } header: {
                    Text("Save folder")
                } footer: {
                    Text("Incoming files are saved here.")
                }
                Section {
                    NavigationLink {
                        PageCustomizationView(model: model)
                    } label: {
                        Label {
                            Text("Sections in the Nexus window")
                        } icon: {
                            TileIcon(symbol: "slider.horizontal.3", color: .indigo)
                        }
                    }
                }
                Section {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        LabeledContent("Language") {
                            Text(Locale.current.localizedString(forLanguageCode: Bundle.main.preferredLocalizations.first ?? "en")?.capitalized ?? "")
                        }
                    }
                } footer: {
                    Text("Opens iOS Settings, where Nexus has its own language.")
                }
                ShareSettings(hub: model.features)
                QuietModeSettings(quiet: model.features.quiet)
                Section {
                    NavigationLink {
                        FeedbackView()
                    } label: {
                        Label {
                            Text("Feedback")
                        } icon: {
                            TileIcon(symbol: "envelope.fill", color: .blue)
                        }
                    }
                    #if !NEXUS_STORE_BUILD
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label {
                            Text("About")
                        } icon: {
                            TileIcon(symbol: "heart.fill", color: .pink)
                        }
                    }
                    #endif
                }
                #if NEXUS_STORE_BUILD
                Section {
                    maintenanceLinks
                } footer: {
                    Text("Version \(Self.version)")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 24)
                }
                #else
                // Check for updates: its own card under About, with the version in it.
                UpdateCheckSection()
                Section {
                    maintenanceLinks
                }
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.chooseSaveDirectory(url)
                }
            }
        }
    }

    @ViewBuilder
    private var maintenanceLinks: some View {
        NavigationLink {
            Form {
                Section {
                    Toggle("Nexus Direct only", isOn: Binding(get: { model.directOnly }, set: model.setDirectOnly))
                    if model.directOnlyError {
                        Text("Could not save the Nexus Direct setting.").foregroundStyle(.red)
                    }
                } footer: {
                    Text("For testing. Restart Nexus on both devices to apply.")
                }
            }
            .navigationTitle("Debug settings")
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            Label {
                Text("Debug settings")
            } icon: {
                TileIcon(symbol: "wrench", color: .gray)
            }
        }
        LogLink(lines: model.logs)
    }
}

private struct PageCustomizationView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Devices", isOn: .constant(true))
                    .disabled(true)
            } footer: {
                Text("Choose the pages and features shown in the Nexus window.")
            }

            if UIDevice.current.userInterfaceIdiom == .pad {
                ForEach(TabletSection.allCases.filter { $0 != .devices }, id: \.self) { section in
                    Section {
                        Toggle(section.title, isOn: Binding(
                            get: { model.pageVisibility.showsTablet(section) },
                            set: { enabled in model.customizePages { $0.setTabletSection(section, enabled: enabled) } }
                        ))
                        .fontWeight(.semibold)
                        if section == .remote {
                            Toggle(LocalizedStringKey(AppFeature.remoteControl.rawValue), isOn: Binding(
                                get: { model.pageVisibility.tabletPageEnabled(.controls) },
                                set: { enabled in model.customizePages { $0.setTabletPage(.controls, enabled: enabled) } }
                            ))
                            .padding(.leading, 14)
                            .disabled(!model.pageVisibility.tabletSectionEnabled(section))
                            Toggle(LocalizedStringKey(AppFeature.trackpad.rawValue), isOn: Binding(
                                get: { model.pageVisibility.featureEnabled(.trackpad) },
                                set: { enabled in model.customizePages { $0.setFeature(.trackpad, enabled: enabled) } }
                            ))
                            .padding(.leading, 14)
                            .disabled(!model.pageVisibility.tabletSectionEnabled(section))
                        } else {
                            ForEach(section.pages) { page in
                                Toggle(LocalizedStringKey(page.title), isOn: Binding(
                                    get: { model.pageVisibility.tabletPageEnabled(page) },
                                    set: { enabled in model.customizePages { $0.setTabletPage(page, enabled: enabled) } }
                                ))
                                .padding(.leading, 14)
                                .disabled(!model.pageVisibility.tabletSectionEnabled(section))
                            }
                        }
                    }
                }
            } else {
                ForEach(AppTab.allCases.filter { $0 != .devices }, id: \.self) { tab in
                    Section {
                        Toggle(LocalizedStringKey(tab.rawValue), isOn: Binding(
                            get: { model.pageVisibility.shows(tab) },
                            set: { enabled in model.customizePages { $0.setTab(tab, enabled: enabled) } }
                        ))
                        .fontWeight(.semibold)

                        ForEach(tab.features, id: \.self) { feature in
                            Toggle(LocalizedStringKey(feature.rawValue), isOn: Binding(
                                get: { model.pageVisibility.featureEnabled(feature) },
                                set: { enabled in model.customizePages { $0.setFeature(feature, enabled: enabled) } }
                            ))
                            .padding(.leading, 14)
                            .disabled(!model.pageVisibility.tabEnabled(tab))
                        }
                    }
                }
            }
        }
        .navigationTitle("Sections in the Nexus window")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings › Log: connections, pairings, transfers, and errors, oldest first, with Copy for a bug report.
private struct LogView: View {
    let lines: [String]
    @State private var copied = false

    var body: some View {
        List {
            if lines.isEmpty {
                ContentUnavailableView("No messages yet", systemImage: "list.bullet.rectangle", description: Text("Connections, pairings, transfers, and errors show up here."))
            } else {
                Section {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !lines.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(copied ? LocalizedStringKey("Log copied") : LocalizedStringKey("Copy log")) {
                        UIPasteboard.general.string = lines.joined(separator: "\n")
                        copied = true
                    }
                }
            }
        }
    }
}

/// Settings › Feedback: the address for bugs and ideas, a button that starts a mail to it, and one that copies it.
private struct FeedbackView: View {
    static let address = "nexus_app_feedback@proton.me"
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    private static var mail: URL? {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let device = UIDevice.current
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = address
        parts.queryItems = [
            URLQueryItem(name: "subject", value: UIDevice.current.userInterfaceIdiom == .pad ? "Nexus feedback (iPad)" : "Nexus feedback (iPhone)"),
            URLQueryItem(name: "body", value: "\n\n—\nNexus \(version), \(device.systemName) \(device.systemVersion)"),
        ]
        return parts.url
    }

    var body: some View {
        Form {
            Section {
                Text("Found a bug or have an idea? Write to us. Say which devices you use and what happened.")
            }
            Section {
                LabeledContent("Email") {
                    Text(verbatim: Self.address)
                        .textSelection(.enabled)
                }
                Button("Write an email") {
                    if let url = Self.mail { openURL(url) }
                }
                Button(copied ? LocalizedStringKey("Address copied") : LocalizedStringKey("Copy address")) {
                    UIPasteboard.general.string = Self.address
                    copied = true
                }
            } footer: {
                Text("Write an email opens your mail app.")
            }
        }
        .navigationTitle("Feedback")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings › About: the two donation pages, opened in the browser. An App Store build sets NEXUS_STORE_BUILD and hides it,
/// because the App Store takes tips only through In-App Purchase.
private struct AboutView: View {
    static let boostyURL = URL(string: "https://boosty.to/un1u6ky/donate")!
    static let tributeURL = URL(string: "https://web.tribute.tg/d/UwQ")!
    @Environment(\.openURL) private var openURL
    @State private var failed: URL?

    var body: some View {
        Form {
            Section {
                Text("Nexus is free. If it helps you, you can support its development.")
            }
            Section {
                Button { open(Self.boostyURL) } label: { Text(verbatim: "Boosty") }
                Button { open(Self.tributeURL) } label: { Text(verbatim: "Tribute") }
            } header: {
                Text("Support Nexus")
            } footer: {
                if let failed {
                    Text("Couldn't open the page. The link is \(failed.absoluteString)")
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func open(_ url: URL) {
        openURL(url) { accepted in failed = accepted ? nil : url }
    }
}

/// Settings, the card under About: the version and Check for updates. It only tells that a version is out and links
/// the release page: iOS does not let an app install an .ipa. An App Store build sets NEXUS_STORE_BUILD and hides it.
private struct UpdateCheckSection: View {
    @State private var checking = false
    @State private var notice: UpdateNotice?
    @State private var updateError: String?

    var body: some View {
        Section {
            Button("Check for updates") { checkForUpdates() }
                .disabled(checking)
            if checking {
                Text("Checking for updates…")
                    .foregroundStyle(.secondary)
            } else if let updateError {
                Text(LocalizedStringKey(updateError))
                    .foregroundStyle(.secondary)
            } else if let notice {
                if notice.available {
                    Text("Version \(notice.version) is out.")
                    Link(destination: notice.releaseURL) { Text("Open the release page") }
                    if !notice.notes.isEmpty {
                        Text(verbatim: notice.notes)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("You have the latest version.")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Version \(SettingsView.version)")
        } footer: {
            Text("Nexus goes to the internet only when you press Check for updates. Install a new version the way you installed this one.")
        }
    }

    private func checkForUpdates() {
        checking = true
        updateError = nil
        notice = nil
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let check = UpdateCheck(
            fetch: UpdateCheck.download(UpdateCheck.session()),
            verify: { manifest, signature, current, kind in
                do {
                    return try NexusUpdateCore.check(manifest: manifest, signature: signature, current: current, kind: kind)
                } catch let failure as NexusUpdateCore.Failure {
                    throw UpdateCheckError(message: failure.message)
                }
            },
            manifestURL: NexusUpdateCore.manifestURL,
            signatureURL: NexusUpdateCore.signatureURL)
        Task {
            do {
                notice = try await check.check(current: current)
            } catch {
                updateError = (error as? UpdateCheckError)?.message ?? UpdateCheck.badList
            }
            checking = false
        }
    }
}

private struct LogLink: View {
    let lines: [String]

    var body: some View {
        NavigationLink {
            LogView(lines: lines)
        } label: {
            Label {
                Text("Log")
            } icon: {
                TileIcon(symbol: "list.bullet.rectangle.fill", color: .gray)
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
                if !prompt.code.isEmpty {
                    PairingCodeText(code: prompt.code)
                    Text("\(prompt.deviceName) shows a code too. Allow only if both codes match: another device on this network can take the same name. Allow asks for Face ID, Touch ID, or your passcode.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Allow this device only if you recognize it. Trust is tied to its key, not its name. Allow asks for Face ID, Touch ID, or your passcode.")
                        .foregroundStyle(.secondary)
                }
                Text("\(prompt.platform) · \(prompt.fingerprintHex.prefix(16))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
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

/// The six pairing digits, large enough to read next to the other screen.
private struct PairingCodeText: View {
    let code: String

    var body: some View {
        Text(code)
            .font(.system(size: 40, weight: .semibold, design: .monospaced))
            .textSelection(.enabled)
            .accessibilityLabel(Text("Pairing code \(code)"))
    }
}

/// Shown on this iPhone while the device it asked to pair decides.
private struct PairingCodeSheet: View {
    let notice: PairingCodeNotice
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(notice.deviceName)
                    .font(.title2.bold())
                PairingCodeText(code: notice.code)
                Text("Check that \(notice.deviceName) shows the same code, then allow it there. If the codes differ, reject it there: another device is answering in its place.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Close", action: close)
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

/// The sheet for a message a computer wrote: identifiable so `.sheet(item:)` can show it.
private struct ComposeSheet: Identifiable {
    let message: MessageCompose
    var id: String { message.recipients.joined(separator: ",") + "|" + message.body }
}

/// Settings › Share from this iPhone: what trusted computers may read while Nexus is open.
private struct ShareSettings: View {
    @ObservedObject var hub: FeatureHub

    var body: some View {
        Section {
            Toggle("Photos", isOn: Binding(get: { hub.sharePhotos }, set: { hub.setShare(FeatureName.photos, $0) }))
            Toggle("Contacts", isOn: Binding(get: { hub.shareContacts }, set: { hub.setShare(FeatureName.contacts, $0) }))
            Toggle("Calendar", isOn: Binding(get: { hub.shareCalendar }, set: { hub.setShare(FeatureName.calendar, $0) }))
        } header: {
            Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("Access for this iPad") : LocalizedStringKey("Access for this iPhone"))
        }
    }
}


private struct QuietModeSettings: View {
    @ObservedObject var quiet: QuietMode

    var body: some View {
        Section {
            Toggle("Share Do Not Disturb", isOn: Binding(get: { quiet.enabled }, set: quiet.setEnabled))
            if quiet.enabled {
                if quiet.statusUnconfirmed {
                    LabeledContent("Focus", value: String(localized: "Last request: On"))
                } else if let current = quiet.current {
                    LabeledContent("Focus", value: current ? String(localized: "On") : String(localized: "Off"))
                } else {
                    Button("Allow Focus status access") { Task { await quiet.authorize() } }
                }
                if let request = quiet.pending {
                    Button(request.on ? "Turn on Do Not Disturb" : "Turn off Do Not Disturb") {
                        quiet.runShortcut(request.on)
                    }
                }
                if quiet.launchFailed { Text("Could not change Focus. Check your shortcuts.").foregroundStyle(.secondary) }
                if quiet.bluetoothConnected { LabeledContent("Bluetooth", value: String(localized: "Connected")) }
                Toggle("Run shortcuts automatically while Nexus is open", isOn: $quiet.automatic)
                DisclosureGroup("Apply requests with a personal automation") {
                    Text("Turn on Do Not Disturb sync in Nexus on both devices.")
                    Text("From this device: To sync changes made in Control Center, add the Nexus filter in Settings → Focus → Do Not Disturb → Add Filter. In the filter, turn on Share Do Not Disturb.")
                    Text("To apply incoming requests while Nexus is open, enable automatic shortcut runs.")
                    Text("In Shortcuts, choose a trigger such as opening an app and select Run Immediately. Add Take pending Do Not Disturb request. Use two If actions to turn Do Not Disturb on or off with Set Focus. For No change, do nothing.")
                    Text("Nexus can stay in the background. The automation checks once when the trigger fires. Receiving a request does not trigger it.")
                }
                .font(.footnote)
                if !quiet.unconfirmedShortcuts.isEmpty {
                    DisclosureGroup("Get missing shortcuts") {
                        Text("Choose a missing shortcut and confirm in Shortcuts. Keep its original name.").font(.footnote)
                        ForEach(quiet.unconfirmedShortcuts, id: \.self) { on in
                            Button(on ? "Add Nexus Focus On" : "Add Nexus Focus Off") { quiet.importShortcut(on) }
                        }
                        if quiet.importFailed {
                            Text("Could not start the import. Check that Shortcuts is installed.").foregroundStyle(.secondary)
                        }
                        Button("Both shortcuts are installed") { quiet.confirmShortcuts() }
                    }
                }
            }
        } footer: {
            if quiet.enabled {
                Text("Nexus runs Nexus Focus On and Nexus Focus Off directly from Shortcuts, including shortcuts synced via iCloud. Automatic changes may replace another Focus.")
            }
        }
    }
}

private struct DirectNetworkSheet: View {
    let network: DirectNetworkPrompt
    let model: AppModel
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label { Text(verbatim: network.name).font(.headline.monospaced()) } icon: {
                        Image(systemName: "wifi")
                    }
                    Button {
                        copied = model.copyDirectPassword(network.id)
                    } label: {
                        if copied {
                            Label("Password copied", systemImage: "checkmark")
                        } else {
                            Label("Copy Wi-Fi password", systemImage: "doc.on.doc")
                        }
                    }
                } footer: {
                    if network.previouslyJoined {
                        Text("Choose this network in Control Center or Settings → Wi-Fi. Copy the password only if asked, then return to Nexus.")
                    } else {
                        Text("Copy the password. Open Control Center, press and hold Wi-Fi and choose this network. If asked, paste the password in Settings and return to Nexus.")
                    }
                }
                Section {
                    HStack {
                        ProgressView()
                        Text("Waiting for Wi-Fi")
                        Spacer()
                        Text(network.deadline, style: .timer).monospacedDigit()
                    }
                    if network.checkNetwork {
                        Button("I joined the Nexus network") { model.confirmDirectNetwork(network.id) }
                    }
                } footer: {
                    if network.checkNetwork {
                        Text("Both networks may use the same IP address. Confirm after you select the Nexus network.")
                    }
                    Text("This network may have no internet access. Stay connected until the transfer finishes.")
                }
            }
            .navigationTitle("Nexus Direct")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelDirectNetwork() }
                }
            }
        }
    }
}

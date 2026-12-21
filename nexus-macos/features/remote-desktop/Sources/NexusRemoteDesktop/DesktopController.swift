import CoreVideo
import Foundation

@MainActor
public final class DesktopController: ObservableObject {
    @Published public var sharing = false
    @Published public var peers: [DesktopPeer] = []
    @Published public var incoming: DesktopRequest?
    @Published public var status = String(localized: "Screen sharing is off.")
    @Published public var viewing = false
    @Published public var selectedPeer: UUID?
    @Published public private(set) var framesPerSecond = 60
    @Published public private(set) var displayedFps: Int?
    @Published public private(set) var displays: [DesktopDisplay] = []
    @Published public private(set) var displayID: UInt32 = 0
    @Published public private(set) var resolutions: [DesktopResolution] = []
    @Published public private(set) var resolutionID = ""
    /// The trusted phones, for the virtual display page: a phone shows the new monitor from its own Nexus.
    @Published public private(set) var phones: [DesktopComputer] = []
    /// The device that shows this computer's virtual monitor now, a phone or a computer.
    @Published public private(set) var displayViewer: UUID?

    private let browser = DesktopBrowser()
    private let probe = DesktopProbe()
    private var probed: [DesktopPeer] = []
    private var probeTimer: Timer?
    private let advertiser = DesktopAdvertiser()
    private var discovered: [DesktopPeer] = []
    private var computers: [DesktopComputer] = []
    private var host: DesktopHost?
    private var hostSocket: DesktopSocket?
    private let viewer = DesktopViewer()
    private var localPublic: Data?
    private var agree: ((UUID, Data) -> Data?)?
    private var selfID: UUID?
    private var trustedIDs: Set<UUID>?
    private var shareName = ""
    private var shareToken = 0
    private var viewingPeer: UUID?
    public var onHostStopped: (() -> Void)?
    public var onViewerDismissed: (() -> Void)?
    public var onConnected: (() -> Void)?
    /// True for the virtual display page: it offers a new monitor instead of an existing screen,
    /// and lists only computers that offer one.
    public let displayMode: Bool
    /// Display mode only. Makes the virtual monitor: width and height in pixels, frame rate. Returns its display ID.
    public var displayProvider: ((Int, Int, Int) async throws -> UInt32)?
    /// Display mode only. The viewer left or sharing stopped, so the virtual monitor can go.
    public var onDisplayReleased: (() -> Void)?
    /// The rotating id from the core, announced instead of the device id. Without it a random id for this launch.
    public var presence: (() -> UUID?)?
    /// Turns an announced id into the trusted computer that sent it.
    public var resolve: ((UUID) -> UUID)? {
        didSet {
            browser.resolve = resolve
            probe.resolve = resolve
        }
    }
    private let fallbackPresence = UUID()
    /// Called right before this controller starts listening for viewers.
    public var onWillShare: (() -> Void)?

    private var viewingMissingSince: ContinuousClock.Instant?
    private var viewingWatch: Timer?

    public init(displayMode: Bool = false) {
        self.displayMode = displayMode
        if displayMode {
            status = String(localized: "Not offered as a display.")
            framesPerSecond = 120
        }
        browser.onPeers = { [weak self] peers in
            guard let self else { return }
            self.discovered = peers
            self.publishPeers()
        }
        probe.onPeers = { [weak self] peers in
            guard let self else { return }
            self.probed = peers
            self.publishPeers()
        }
        viewer.onPicture = { [weak self] in
            self?.objectWillChange.send()
        }
        viewer.onFps = { [weak self] fps in
            guard let self, self.viewing else { return }
            self.showFps(fps)
        }
        viewer.onStatus = { [weak self] text in
            self?.status = text
            if text == String(localized: "Connected.") {
                self?.onConnected?()
            }
            if text == String(localized: "The other computer declined the screen.") {
                self?.viewing = false
                self?.viewingPeer = nil
                self?.viewingMissingSince = nil
                self?.onViewerDismissed?()
            }
        }
        viewingWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.watchViewing()
                self?.rotateAnnouncement()
            }
        }
        viewer.onStopped = { [weak self] in
            self?.remoteClosed()
        }
    }

    /// The core draws a new id every 15 minutes and on another network. The service follows it.
    private func rotateAnnouncement() {
        guard sharing, let next = presence?() else { return }
        advertiser.rotate(id: next)
    }

    public func refreshList() {
        browser.refresh()
        sendProbe()
    }

    /// Asks each trusted computer at its file-session address, for networks that carry no mDNS.
    private func sendProbe() {
        guard selfID != nil, localPublic != nil else { return }
        // A rotating id and no key, as in every announcement: the computer asked reads them back through its core.
        probe.send(DesktopProbeMessage.targets(computers), localID: presence?() ?? fallbackPresence, publicKey: Data(count: 65))
    }

    public func setComputers(_ found: [DesktopComputer]) {
        computers = found
        let trustedPhones = found.filter(\.phone).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if trustedPhones != phones { phones = trustedPhones }
        publishPeers()
    }

    /// A phone can be a display too. It is never listed as a computer, but the host names it when it asks.
    static func phoneNames(_ computers: [DesktopComputer]) -> [DesktopPeer] {
        computers.filter(\.phone).map { DesktopPeer(id: $0.id, name: $0.name, host: "", port: 0) }
    }

    private func publishPeers() {
        let wanted = displayMode ? "display" : ""
        let found = DesktopProbeMessage.merge(discovered: discovered, probed: probed)
        let merged = DesktopTarget.visible(discovered: found, computers: computers).filter { $0.mode == wanted }
        peers = merged
        host?.setPeers(merged + Self.phoneNames(computers))
        host?.setPhones(Set(computers.filter(\.phone).map(\.id)), tablets: Set(computers.filter(\.tablet).map(\.id)))
        guard let id = viewingPeer, viewing else { return }
        if merged.contains(where: { $0.id == id }) {
            viewingMissingSince = nil
        } else if viewingMissingSince == nil {
            viewingMissingSince = .now
        }
    }

    public func setIdentity(publicKey: Data?, agree: ((UUID, Data) -> Data?)?) {
        localPublic = publicKey?.count == 65 ? publicKey : nil
        self.agree = agree
        host?.setIdentity(publicKey: localPublic, agree: agree)
        viewer.setIdentity(publicKey: localPublic, agree: agree)
    }

    /// The devices trusted now. A viewer that is not among them loses the screen at once and is forgotten.
    public func setTrusted(_ ids: Set<UUID>) {
        trustedIDs = ids
        host?.keepTrusted(ids)
    }

    public func browse(selfID: UUID?) {
        self.selfID = selfID
        browser.selfID = selfID
        browser.start()
        probeTimer?.invalidate()
        probeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sendProbe() }
        }
        sendProbe()
        refreshDisplays()
    }

    public func refreshDisplays() {
        displays = DesktopDisplays.current()
        if !displays.contains(where: { $0.id == displayID }) {
            displayID = DesktopDisplays.choose(displays, id: displayID)?.id ?? CGMainDisplayID()
        }
        refreshResolutions()
    }

    public func setDisplay(_ id: UInt32) {
        guard id != displayID else { return }
        displayID = id
        refreshResolutions()
        restartSharing()
    }

    public func setResolution(_ id: String) {
        guard id != resolutionID, resolutions.contains(where: { $0.id == id }) else { return }
        resolutionID = id
        restartSharing()
    }

    private func refreshResolutions() {
        let display = DesktopDisplays.choose(displays, id: displayID)
        resolutions = DesktopResolutions.choices(width: display?.width ?? 0, height: display?.height ?? 0)
        if resolutions.contains(where: { $0.id == resolutionID }) {
            return
        }
        resolutionID = resolutions.last?.id ?? ""
    }

    private func restartSharing() {
        guard sharing, let selfID else { return }
        let name = shareName
        stopSharing()
        share(id: selfID, name: name)
    }

    public func share(id: UUID, name: String) {
        guard !sharing else { return }
        // Both pages listen on the same port, so the other one stops first.
        onWillShare?()
        if displayMode {
            offerDisplay(id: id, name: name)
            return
        }
        sharing = true
        shareToken += 1
        let token = shareToken
        status = String(localized: "Starting the screen…")
        selfID = id
        shareName = name
        browser.selfID = id
        if displays.isEmpty {
            refreshDisplays()
        }
        let chosen = DesktopDisplays.choose(displays, id: displayID)
        displayID = chosen?.id ?? CGMainDisplayID()
        let label = chosen?.name ?? "the main screen"
        let shown = displayID
        Task { [self] in
            let socket: DesktopSocket
            do {
                socket = try DesktopSocket()
            } catch {
                status = error.localizedDescription
                sharing = false
                return
            }
            let session = DesktopHost(socket: socket)
            session.localID = id
            session.presence = presence
            session.resolve = resolve
            session.setIdentity(publicKey: localPublic, agree: agree)
            session.setFrameRate(framesPerSecond)
            session.displayID = shown
            if let size = resolutions.first(where: { $0.id == resolutionID }) ?? resolutions.last {
                session.outputWidth = size.width
                session.outputHeight = size.height
            }
            session.setPeers(peers + Self.phoneNames(computers))
            session.setPhones(Set(computers.filter(\.phone).map(\.id)), tablets: Set(computers.filter(\.tablet).map(\.id)))
            if let ids = trustedIDs { session.keepTrusted(ids) }
            session.onHello = { [weak self] name in
                guard let self, self.incoming == nil else { return }
                self.incoming = DesktopRequest(name: name)
            }
            host = session
            hostSocket = socket
            do {
                let port = try await session.start()
                guard token == shareToken else {
                    session.stop()
                    return
                }
                advertiser.publish(name: name, id: presence?() ?? fallbackPresence, port: Int(port))
                if DesktopControl.isTrusted {
                    status = String(localized: "Sharing \(label).")
                } else {
                    DesktopControl.prompt()
                    status = String(localized: "Sharing \(label). Allow Nexus in Accessibility settings so this Mac accepts the pointer and keyboard.")
                }
            } catch {
                status = error.localizedDescription
                stopSharing()
            }
        }
    }

    private func offerDisplay(id: UUID, name: String) {
        sharing = true
        shareToken += 1
        let token = shareToken
        status = String(localized: "Starting…")
        selfID = id
        shareName = name
        browser.selfID = id
        Task { [self] in
            let socket: DesktopSocket
            do {
                socket = try DesktopSocket()
            } catch {
                status = error.localizedDescription
                sharing = false
                return
            }
            let session = DesktopHost(socket: socket)
            session.localID = id
            session.presence = presence
            session.resolve = resolve
            session.setIdentity(publicKey: localPublic, agree: agree)
            session.setFrameRate(framesPerSecond)
            session.setPeers(peers + Self.phoneNames(computers))
            session.setPhones(Set(computers.filter(\.phone).map(\.id)), tablets: Set(computers.filter(\.tablet).map(\.id)))
            if let ids = trustedIDs { session.keepTrusted(ids) }
            let provider = displayProvider
            session.displayProvider = { width, height, rate in
                guard let provider else { throw DesktopError.noDisplay }
                return try await provider(width, height, rate)
            }
            session.onHello = { [weak self] name in
                guard let self, self.incoming == nil else { return }
                self.incoming = DesktopRequest(name: name)
            }
            session.onViewerLeft = { [weak self] in
                guard let self, self.host === session else { return }
                self.status = String(localized: "Waiting for a computer to use as a display.")
                self.displayViewer = nil
                self.onDisplayReleased?()
            }
            session.onAccepted = { [weak self] name in
                guard let self, self.host === session else { return }
                self.status = String(localized: "\(name) is this Mac's display.")
                self.displayViewer = session.currentViewer
            }
            session.onDisplayFailed = { [weak self] text in
                guard let self, self.host === session else { return }
                self.status = text
                self.displayViewer = nil
                self.onDisplayReleased?()
            }
            host = session
            hostSocket = socket
            do {
                let port = try await session.start()
                guard token == shareToken else {
                    session.stop()
                    return
                }
                advertiser.publish(name: name, id: presence?() ?? fallbackPresence, port: Int(port), mode: "display")
                if DesktopControl.isTrusted {
                    status = String(localized: "Waiting for a computer to use as a display.")
                } else {
                    DesktopControl.prompt()
                    status = String(localized: "Waiting for a computer. Allow Nexus in Accessibility settings so this Mac accepts the pointer and keyboard.")
                }
            } catch {
                status = error.localizedDescription
                stopSharing()
            }
        }
    }

    public func setFrameRate(_ rate: Int) {
        let next = rate >= 120 ? 120 : 60
        guard next != framesPerSecond else { return }
        framesPerSecond = next
        if displayMode {
            // The monitor itself runs at this rate, so it is made again.
            restartOffer()
            return
        }
        host?.setFrameRate(next)
    }

    private func restartOffer() {
        guard sharing, let selfID else { return }
        let name = shareName
        stopSharing()
        share(id: selfID, name: name)
    }

    public func stopSharing() {
        shareToken += 1
        advertiser.stop()
        host?.stop()
        host = nil
        hostSocket = nil
        incoming = nil
        sharing = false
        displayViewer = nil
        status = displayMode ? String(localized: "Not offered as a display.") : String(localized: "Screen sharing is off.")
        if displayMode {
            onDisplayReleased?()
        }
    }

    public func allow() {
        host?.allow()
        incoming = nil
        status = displayMode ? String(localized: "Adding the display…") : String(localized: "A Mac is viewing this screen.")
    }

    public func reject() {
        host?.reject()
        incoming = nil
    }

    public func incomingDismissed() {
        host?.promptClosed()
    }

    /// Display mode: `display` is this screen's size in pixels, sent so the other computer makes a monitor that fits it.
    public func view(_ peer: DesktopPeer, display: (width: Int, height: Int)? = nil) {
        viewer.close()
        displayedFps = nil
        viewingMissingSince = nil
        viewing = true
        viewingPeer = peer.id
        // The hello names this Mac by its rotating id, as every announcement does.
        viewer.localID = presence?() ?? fallbackPresence
        status = String(localized: "Asking \(peer.name) to share the screen…")
        viewer.onPicture = { [weak self] in
            self?.objectWillChange.send()
        }
        do {
            viewer.setIdentity(publicKey: localPublic, agree: agree)
            try viewer.open(host: peer.host, port: peer.port, remoteID: peer.id, display: display)
        } catch {
            status = error.localizedDescription
            viewing = false
        }
    }

    public func closeView() {
        viewingPeer = nil
        viewingMissingSince = nil
        viewer.close()
        displayedFps = nil
        viewing = false
    }

    private func watchViewing() {
        // A missed Bonjour refresh is not the host leaving. Keep the picture while packets still arrive.
        guard viewing, let missing = viewingMissingSince else { return }
        if viewer.hasRecentTraffic(within: 5000) || missing.duration(to: .now) < .seconds(8) {
            return
        }
        viewingMissingSince = nil
        remoteClosed()
    }

    private func remoteClosed() {
        guard viewing else { return }
        viewing = false
        viewingPeer = nil
        viewingMissingSince = nil
        status = String(localized: "The other computer stopped sharing.")
        displayedFps = nil
        viewer.close()
        onHostStopped?()
    }

    private func showFps(_ fps: Int) {
        guard viewing else { return }
        displayedFps = fps
        DesktopWindow.showFrameRate(fps)
    }

    func cursorFrame() -> DesktopCursorFrame? {
        viewer.cursorFrame()
    }

    public func latestFrame() -> (CVPixelBuffer, Int, Int)? {
        return viewer.frames.load()
    }

    public func movePointer(viewX: CGFloat, viewY: CGFloat, viewWidth: CGFloat, viewHeight: CGFloat) {
        viewer.move(viewX: viewX, viewY: viewY, viewWidth: viewWidth, viewHeight: viewHeight)
    }

    public func mouseButton(_ button: UInt8, down: Bool, viewX: CGFloat, viewY: CGFloat, viewWidth: CGFloat, viewHeight: CGFloat) {
        viewer.button(button, down: down, viewX: viewX, viewY: viewY, viewWidth: viewWidth, viewHeight: viewHeight)
    }

    public func key(_ code: UInt16, down: Bool, modifiers: UInt8 = 0) {
        viewer.key(code, down: down, modifiers: modifiers)
    }

    public func scroll(_ delta: Int16) {
        viewer.scroll(delta)
    }
}

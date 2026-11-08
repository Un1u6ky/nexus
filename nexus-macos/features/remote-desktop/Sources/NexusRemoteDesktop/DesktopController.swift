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

    private let browser = DesktopBrowser()
    private let advertiser = DesktopAdvertiser()
    private var discovered: [DesktopPeer] = []
    private var computers: [DesktopComputer] = []
    private var host: DesktopHost?
    private var hostSocket: DesktopSocket?
    private let viewer = DesktopViewer()
    private var localPublic: Data?
    private var agree: ((UUID, Data) -> Data?)?
    private let mirror = DesktopMirror()
    private let mirrorFrames = FrameStore()
    private let previewRate = FpsCounter()
    private var mirroring = false
    private var selfID: UUID?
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
            Task { @MainActor in self?.watchViewing() }
        }
        viewer.onStopped = { [weak self] in
            self?.remoteClosed()
        }
    }

    public func refreshList() {
        browser.refresh()
    }

    public func setComputers(_ found: [DesktopComputer]) {
        computers = found
        publishPeers()
    }

    private func publishPeers() {
        let wanted = displayMode ? "display" : ""
        let merged = DesktopTarget.visible(discovered: discovered, computers: computers).filter { $0.mode == wanted }
        peers = merged
        host?.setPeers(merged)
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

    public func browse(selfID: UUID?) {
        self.selfID = selfID
        browser.selfID = selfID
        browser.start()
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
            session.setIdentity(publicKey: localPublic, agree: agree)
            session.setFrameRate(framesPerSecond)
            session.displayID = shown
            if let size = resolutions.first(where: { $0.id == resolutionID }) ?? resolutions.last {
                session.outputWidth = size.width
                session.outputHeight = size.height
            }
            session.setPeers(peers)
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
                advertiser.publish(name: name, id: id, port: Int(port))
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
            session.setIdentity(publicKey: localPublic, agree: agree)
            session.setFrameRate(framesPerSecond)
            session.setPeers(peers)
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
                self.onDisplayReleased?()
            }
            session.onAccepted = { [weak self] name in
                guard let self, self.host === session else { return }
                self.status = String(localized: "\(name) is this Mac's display.")
            }
            session.onDisplayFailed = { [weak self] text in
                guard let self, self.host === session else { return }
                self.status = text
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
                advertiser.publish(name: name, id: id, port: Int(port), mode: "display")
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
        mirror.stop()
        mirroring = false
        viewer.close()
        displayedFps = nil
        viewingMissingSince = nil
        viewing = true
        viewingPeer = peer.id
        viewer.localID = selfID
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

    public func preview(excluding windowID: UInt32?) {
        viewing = false
        displayedFps = nil
        mirroring = true
        status = String(localized: "Showing this screen.")
        let frames = mirrorFrames
        let rate = previewRate
        mirror.onFrame = { [weak self] image in
            frames.store(image, width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            guard let fps = rate.tick(now) else { return }
            DispatchQueue.main.async {
                guard let self, self.mirroring else { return }
                self.showFps(fps)
            }
        }
        Task { [self] in
            do {
                try await mirror.start(excluding: windowID, displayID: displayID)
            } catch {
                status = error.localizedDescription
                mirroring = false
            }
        }
    }

    public func closeView() {
        let wasMirroring = mirroring
        viewingPeer = nil
        viewingMissingSince = nil
        mirror.stop()
        mirroring = false
        viewer.close()
        displayedFps = nil
        viewing = false
        if wasMirroring, !sharing {
            status = String(localized: "Screen sharing is off.")
        }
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
        guard viewing || mirroring else { return }
        displayedFps = fps
        DesktopWindow.showFrameRate(fps)
    }

    func cursorFrame() -> DesktopCursorFrame? {
        viewer.cursorFrame()
    }

    public func latestFrame() -> (CVPixelBuffer, Int, Int)? {
        if mirroring, let frame = mirrorFrames.load() {
            return frame
        }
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

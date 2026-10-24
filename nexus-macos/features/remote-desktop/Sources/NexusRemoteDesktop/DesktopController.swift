import CoreVideo
import Foundation

@MainActor
public final class DesktopController: ObservableObject {
    @Published public var sharing = false
    @Published public var peers: [DesktopPeer] = []
    @Published public var incoming: DesktopRequest?
    @Published public var status = "Screen sharing is off."
    @Published public var viewing = false
    @Published public var selectedPeer: UUID?
    @Published public private(set) var framesPerSecond = 60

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
    private var mirroring = false
    private var selfID: UUID?
    private var viewingPeer: UUID?
    public var onHostStopped: (() -> Void)?
    public var onViewerDismissed: (() -> Void)?
    public var onConnected: (() -> Void)?

    private var viewingMissingSince: ContinuousClock.Instant?
    private var viewingWatch: Timer?

    public init() {
        browser.onPeers = { [weak self] peers in
            guard let self else { return }
            self.discovered = peers
            self.publishPeers()
        }
        viewer.onPicture = { [weak self] in
            self?.objectWillChange.send()
        }
        viewer.onStatus = { [weak self] text in
            self?.status = text
            if text == "Connected." {
                self?.onConnected?()
            }
            if text == "The other computer declined the screen." {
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
        var merged = discovered
        for computer in computers where computer.phone {
            merged.removeAll { $0.id == computer.id }
        }
        for computer in computers where !computer.phone {
            let mdns = discovered.first { $0.id == computer.id }
            guard let host = DesktopTarget.choose(sessionHost: computer.host, mdnsHost: mdns?.host ?? "", online: computer.online, computer: true) else { continue }
            let peer = DesktopPeer(id: computer.id, name: computer.name.isEmpty ? (mdns?.name ?? computer.name) : computer.name, host: host, port: DesktopTarget.port)
            if let index = merged.firstIndex(where: { $0.id == computer.id }) {
                merged[index] = peer
            } else {
                merged.append(peer)
            }
        }
        merged.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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
    }

    public func share(id: UUID, name: String) {
        guard !sharing else { return }
        sharing = true
        status = "Starting the screen…"
        selfID = id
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
            session.onHello = { [weak self] name in
                guard let self, self.incoming == nil else { return }
                self.incoming = DesktopRequest(name: name)
            }
            host = session
            hostSocket = socket
            do {
                let port = try await session.start()
                advertiser.publish(name: name, id: id, port: Int(port))
                if DesktopControl.isTrusted {
                    status = "Sharing the main screen."
                } else {
                    DesktopControl.prompt()
                    status = "Sharing the main screen. Allow Nexus in Accessibility settings so this Mac accepts the pointer and keyboard."
                }
            } catch {
                status = error.localizedDescription
                stopSharing()
            }
        }
    }

    public func setFrameRate(_ rate: Int) {
        let next = rate >= 120 ? 120 : 60
        framesPerSecond = next
        host?.setFrameRate(next)
    }

    public func stopSharing() {
        advertiser.stop()
        host?.stop()
        host = nil
        hostSocket = nil
        incoming = nil
        sharing = false
        status = "Screen sharing is off."
    }

    public func allow() {
        host?.allow()
        incoming = nil
        status = "A Mac is viewing this screen."
    }

    public func reject() {
        host?.reject()
        incoming = nil
    }

    public func incomingDismissed() {
        host?.promptClosed()
    }

    public func view(_ peer: DesktopPeer) {
        mirror.stop()
        mirroring = false
        viewer.close()
        viewingMissingSince = nil
        viewing = true
        viewingPeer = peer.id
        viewer.localID = selfID
        status = "Asking \(peer.name) to share the screen…"
        viewer.onPicture = { [weak self] in
            self?.objectWillChange.send()
        }
        do {
            viewer.setIdentity(publicKey: localPublic, agree: agree)
            try viewer.open(host: peer.host, port: peer.port, remoteID: peer.id)
        } catch {
            status = error.localizedDescription
            viewing = false
        }
    }

    public func preview(excluding windowID: UInt32?) {
        viewing = false
        mirroring = true
        status = "Showing this screen."
        let frames = mirrorFrames
        mirror.onFrame = { image in
            frames.store(image, width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
        }
        Task { [self] in
            do {
                try await mirror.start(excluding: windowID)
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
        viewing = false
        if wasMirroring, !sharing {
            status = "Screen sharing is off."
        }
    }

    private func watchViewing() {
        // A missed Bonjour refresh is not the host leaving. Keep the picture while frames still arrive.
        guard viewing, let missing = viewingMissingSince else { return }
        if viewer.hasRecentVideo(within: 5000) || missing.duration(to: .now) < .seconds(8) {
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
        status = "The other computer stopped sharing."
        viewer.close()
        onHostStopped?()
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

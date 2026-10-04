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

    private let browser = DesktopBrowser()
    private let advertiser = DesktopAdvertiser()
    private var host: DesktopHost?
    private var hostSocket: DesktopSocket?
    private let viewer = DesktopViewer()
    private let mirror = DesktopMirror()
    private let mirrorFrames = FrameStore()
    private var mirroring = false
    private var selfID: UUID?

    public init() {
        browser.onPeers = { [weak self] peers in
            self?.peers = peers
            self?.host?.setPeers(peers)
        }
        viewer.onPicture = { [weak self] in
            self?.objectWillChange.send()
        }
        viewer.onStatus = { [weak self] text in
            self?.status = text
            if text == "The other Mac declined the screen." { self?.viewing = false }
        }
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
            session.setPeers(peers)
            session.onHello = { [weak self] name in
                self?.incoming = DesktopRequest(name: name)
            }
            host = session
            hostSocket = socket
            do {
                let port = try await session.start()
                advertiser.publish(name: name, id: id, port: Int(port))
                status = "Sharing the main screen."
            } catch {
                status = error.localizedDescription
                stopSharing()
            }
        }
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

    public func view(_ peer: DesktopPeer) {
        viewer.close()
        viewing = true
        status = "Asking \(peer.name) to share the screen…"
        viewer.onPicture = { [weak self] in
            self?.objectWillChange.send()
        }
        do {
            try viewer.open(host: peer.host, port: peer.port)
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
        mirror.stop()
        mirroring = false
        viewer.close()
        viewing = false
        if wasMirroring, !sharing {
            status = "Screen sharing is off."
        }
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

    public func key(_ code: UInt16, down: Bool) {
        viewer.key(code, down: down)
    }

    public func scroll(_ delta: Int16) {
        viewer.scroll(delta)
    }
}

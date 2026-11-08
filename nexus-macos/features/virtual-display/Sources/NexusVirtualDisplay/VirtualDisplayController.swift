import AppKit
import Foundation
import NexusRemoteDesktop

/// Virtual display: this Mac gets a new monitor that another computer shows full screen,
/// or this Mac's screen becomes the monitor of another computer. The picture and input go over NXRD.
@MainActor
public final class VirtualDisplayController: ObservableObject {
    public let desktop = DesktopController(displayMode: true)
    @Published public private(set) var framesPerSecond: Int
    private let screen = VirtualScreen()
    private static let rateKey = "virtualDisplayRate"

    public init() {
        let saved = UserDefaults.standard.integer(forKey: Self.rateKey)
        let rate = saved == 0 ? VirtualDisplayPlan.defaultRate : VirtualDisplayPlan.rate(saved)
        framesPerSecond = rate
        desktop.setFrameRate(rate)
        let screen = screen
        desktop.displayProvider = { width, height, rate in
            try await screen.create(width: width, height: height, rate: rate)
        }
        desktop.onDisplayReleased = {
            screen.remove()
        }
    }

    public var offering: Bool { desktop.sharing }

    public func offer(id: UUID, name: String) {
        desktop.share(id: id, name: name)
    }

    public func stop() {
        desktop.stopSharing()
    }

    public func setFrameRate(_ rate: Int) {
        let next = VirtualDisplayPlan.rate(rate)
        framesPerSecond = next
        UserDefaults.standard.set(next, forKey: Self.rateKey)
        desktop.setFrameRate(next)
    }

    /// Shows the other computer's new monitor full screen on the screen this window is on.
    public func use(_ peer: DesktopPeer) {
        let target = NSApp.keyWindow?.screen ?? NSScreen.main
        let pixels = DesktopWindow.pixelSize(of: target) ?? (1920, 1080)
        let size = VirtualDisplayPlan.fit(width: pixels.width, height: pixels.height)
        let controller = desktop
        desktop.onConnected = {
            DesktopWindow.showFullScreen(controller: controller, title: String(localized: "Display for \(peer.name)"), on: target)
        }
        desktop.view(peer, display: size)
    }
}

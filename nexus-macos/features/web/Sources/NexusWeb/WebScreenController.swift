import CoreGraphics
import Foundation
import NexusVirtualDisplay

/// Handles the WebScreen events from Nexus Web: starts and stops the screen stream, changes quality,
/// refreshes the keyframe, and scales down capture when a browser reports loss. Automatic quality
/// changes keep the same physical or virtual monitor so macOS keeps the windows in place.
@MainActor
public final class WebScreenController {
    public let sendFrame: (Data, UInt64, Bool, UInt16, UInt16, UInt16) -> Void
    public let reportError: (String, String) -> Void
    public var onStateChange: (() -> Void)?

    private var stream: WebScreenStream?
    private var quality = (width: 1920, height: 1080, fps: 60)
    private var active = false
    private var starting = false
    private var run = 0
    private var lastAdapt = Date.distantPast
    private let virtualScreen = VirtualScreen()
    private var virtualDisplay = false

    public init(
        sendFrame: @escaping (Data, UInt64, Bool, UInt16, UInt16, UInt16) -> Void,
        reportError: @escaping (String, String) -> Void
    ) {
        self.sendFrame = sendFrame
        self.reportError = reportError
    }

    public var isActive: Bool { active }

    public func handle(json: String) {
        guard let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = value["action"] as? String else { return }
        let width = UInt16(clamping: (value["width"] as? NSNumber)?.intValue ?? Int(quality.width))
        let height = UInt16(clamping: (value["height"] as? NSNumber)?.intValue ?? Int(quality.height))
        let fps = UInt16(clamping: (value["fps"] as? NSNumber)?.intValue ?? Int(quality.fps))
        switch action {
        case "start":
            let next = normalized(width, height, fps)
            virtualDisplay = (value["virtual"] as? Bool) ?? false
            start(width: next.width, height: next.height, fps: next.fps)
        case "stop":
            stop()
        case "keyframe", "refresh":
            stream?.requestKeyframe()
        case "quality":
            let next = normalized(width, height, fps)
            guard active || starting else { return }
            start(width: next.width, height: next.height, fps: next.fps)
        case "stats":
            guard active, !starting else { return }
            let dropped = (value["dropped"] as? NSNumber)?.intValue ?? 0
            let latency = (value["latencyMs"] as? NSNumber)?.doubleValue ?? 0
            let queue = (value["queue"] as? NSNumber)?.intValue ?? 0
            if dropped > 2 || latency > 250 || queue > 2 {
                adaptDown()
            }
        default:
            break
        }
    }

    private func normalized(_ width: UInt16, _ height: UInt16, _ fps: UInt16) -> (width: Int, height: Int, fps: Int) {
        let size: (Int, Int)
        switch (width, height) {
        case (3000..., 1900...): size = (3840, 2160)
        case (2000..., 1300...): size = (2560, 1440)
        case (1700..., 1000...): size = (1920, 1080)
        default: size = (1280, 720)
        }
        let rate = fps >= 90 ? 120 : fps >= 45 ? 60 : 30
        return (size.0, size.1, rate)
    }

    private func mainDisplayPixelSize() -> (width: Int, height: Int) {
        let id = CGMainDisplayID()
        if let mode = CGDisplayCopyDisplayMode(id), mode.pixelWidth >= 2, mode.pixelHeight >= 2 {
            return (mode.pixelWidth, mode.pixelHeight)
        }
        let modes = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode]) ?? []
        let native = modes.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
        let width = native?.pixelWidth ?? CGDisplayPixelsWide(id)
        let height = native?.pixelHeight ?? CGDisplayPixelsHigh(id)
        return (max(2, width), max(2, height))
    }

    private func captureSize(for width: Int, height: Int) -> (width: Int, height: Int) {
        let display = mainDisplayPixelSize()
        return WebScreenPlan.captureSize(displayWidth: display.width, displayHeight: display.height, requestedWidth: width, requestedHeight: height)
    }

    private func start(width: Int, height: Int, fps: Int, adapting: Bool = false) {
        run += 1
        let token = run
        starting = true
        quality = (width, height, fps)
        let virtual = virtualDisplay
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            stop()
            reportError("no_screen_recording", "Screen Recording permission is required on this Mac.")
            return
        }
        Task { [weak self] in
            guard let self, self.run == token else { return }
            self.stream?.stop()
            self.stream = nil
            guard self.run == token else { return }
            let capture: (width: Int, height: Int)
            let display: UInt32
            if virtual {
                capture = (width: max(2, width) & ~1, height: max(2, height) & ~1)
                if adapting, let existing = self.virtualScreen.displayID {
                    display = existing
                } else {
                    do {
                        display = try await self.virtualScreen.create(width: capture.width, height: capture.height, rate: fps)
                    } catch {
                        self.fail(error, token: token)
                        return
                    }
                }
            } else {
                self.virtualScreen.remove()
                display = CGMainDisplayID()
                capture = self.captureSize(for: width, height: height)
            }
            guard self.run == token else { return }
            let stream = WebScreenStream(onFrame: self.sendFrame)
            stream.onFailure = { [weak self] error in
                Task { @MainActor in self?.fail(error, token: token) }
            }
            self.stream = stream
            do {
                try await stream.start(width: capture.width, height: capture.height, fps: fps, displayID: display)
                guard self.run == token else {
                    stream.stop()
                    return
                }
                self.starting = false
                self.active = true
                self.onStateChange?()
            } catch {
                self.fail(error, token: token)
            }
        }
    }

    private func fail(_ error: Error, token: Int) {
        guard token == run else { return }
        let code = (error as? WebScreenError)?.code ?? "core"
        reportError(code, error.localizedDescription)
        stop()
    }

    private func adaptDown() {
        let now = Date()
        guard now.timeIntervalSince(lastAdapt) >= 4 else { return }
        lastAdapt = now
        let next: (Int, Int, Int)
        switch quality {
        case (_, _, 120): next = (quality.width, quality.height, 60)
        case (3840, _, 60): next = (2560, 1440, 60)
        case (2560, _, 60): next = (1920, 1080, 60)
        case (1920, _, 60): next = (1280, 720, 60)
        case (_, _, 60): next = (quality.width, quality.height, 30)
        case (1920, _, _): next = (1280, 720, 30)
        default: next = (quality.width, quality.height, 30)
        }
        guard next != quality else { return }
        start(width: next.0, height: next.1, fps: next.2, adapting: true)
    }

    public func stop() {
        run += 1
        starting = false
        stream?.stop()
        stream = nil
        virtualScreen.remove()
        if active {
            active = false
            onStateChange?()
        }
    }
}

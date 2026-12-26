import Carbon
import CoreGraphics
import CoreVideo
import Foundation
import NexusRemoteDesktop

/// Proxies browser screen viewing and remote input to another trusted desktop over NXRD.
/// The host computer stays the only HTTPS peer for the browser; it relays decoded frames as H.264
/// and turns browser input into the remote viewer's pointer and keyboard packets.
public final class WebRemoteDesktop: @unchecked Sendable {
    private struct Session {
        let device: UUID
        let relay: DesktopRelay
        let injector: DesktopRelayInjector
        let input: WebInputController
        var encoder: WebH264Encoder?
        var screen = false
        var screenWidth = 1920
        var screenHeight = 1080
        var screenFps = 60
        var inputActive = false
    }

    private let lock = NSLock()
    private var sessions: [UUID: Session] = [:]
    private let hostID: UUID
    private let sendFrame: WebScreenStream.FrameHandler
    private let reportError: (String, String) -> Void
    private let endpoint: (UUID) -> (host: String, port: UInt16)?
    private let identity: () -> Data?
    private let agree: (UUID, Data) -> Data?
    private let presence: () -> UUID?

    public init(
        hostID: UUID,
        endpoint: @escaping (UUID) -> (host: String, port: UInt16)?,
        identity: @escaping () -> Data?,
        agree: @escaping (UUID, Data) -> Data?,
        presence: @escaping () -> UUID?,
        sendFrame: @escaping WebScreenStream.FrameHandler,
        reportError: @escaping (String, String) -> Void
    ) {
        self.hostID = hostID
        self.endpoint = endpoint
        self.identity = identity
        self.agree = agree
        self.presence = presence
        self.sendFrame = sendFrame
        self.reportError = reportError
    }

    private static func parser(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func device(from value: [String: Any]) -> UUID? {
        guard let text = value["device"] as? String else { return nil }
        return UUID(uuidString: text)
    }

    private func withLock<T>(_ body: (inout [UUID: Session]) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&sessions)
    }

    /// Returns true when the event belongs to a remote computer instead of this Mac.
    public func handleScreen(json: String) -> Bool {
        guard let value = Self.parser(json), let action = value["action"] as? String else { return false }
        if let device = Self.device(from: value) {
            guard device != hostID else { return false }
            switch action {
            case "start":
                startScreen(device: device, value: value)
            case "stop":
                stopScreen(device: device)
            case "keyframe", "refresh":
                withLock { $0[device]?.encoder?.requestKeyframe() }
            case "quality":
                updateScreen(device: device, value: value)
            default:
                break
            }
            return true
        }
        if action == "stop" {
            stopAllScreens()
        }
        return false
    }

    /// Returns true when input belongs to a remote computer.
    public func handleInput(json: String) -> Bool {
        guard let value = Self.parser(json), let kind = value["kind"] as? String else { return false }
        if let device = Self.device(from: value) {
            guard device != hostID else { return false }
            routeInput(device: device, kind: kind, value: value, json: json)
            return true
        }
        // The server's idle release and socket stop carry no device. Apply them to remote sessions
        // as well as to the local one.
        lock.lock()
        let active = Array(sessions.keys)
        lock.unlock()
        if kind == "control", let action = value["action"] as? String, action == "release" || action == "stop" {
            for device in active {
                lock.lock()
                let session = sessions[device]
                lock.unlock()
                session?.input.handle(json)
                if action == "stop" { closeInput(device: device) }
            }
        }
        return false
    }

    private func routeInput(device: UUID, kind: String, value: [String: Any], json: String) {
        if kind == "control", value["action"] as? String == "stop" {
            lock.lock()
            let current = sessions[device]
            lock.unlock()
            current?.input.handle(json)
            closeInput(device: device)
            return
        }
        let session: Session?
        if kind == "control", value["action"] as? String == "start" {
            session = ensureSession(device: device)
            lock.lock()
            if var current = sessions[device] {
                current.inputActive = true
                sessions[device] = current
            }
            lock.unlock()
        } else {
            lock.lock()
            session = sessions[device]
            lock.unlock()
        }
        session?.input.handle(json)
    }

    private func closeInput(device: UUID) {
        lock.lock()
        sessions[device]?.inputActive = false
        let empty = sessions[device].map { !$0.screen && !$0.inputActive } ?? false
        let removed = empty ? sessions.removeValue(forKey: device) : nil
        lock.unlock()
        removed?.encoder?.invalidate()
        removed?.relay.close()
    }

    private func ensureSession(device: UUID, display: (Int, Int)? = nil) -> Session? {
        lock.lock()
        if let existing = sessions[device] {
            lock.unlock()
            return existing
        }
        lock.unlock()
        guard let target = endpoint(device) else {
            reportError("device_offline", "That computer is not on this network.")
            return nil
        }
        let relay = DesktopRelay(publicKey: identity(), agree: agree)
        let injector = DesktopRelayInjector(relay: relay)
        let input = WebInputController(injector: injector, idleTimeout: 2.0)
        let created = Session(device: device, relay: relay, injector: injector, input: input)
        lock.lock()
        sessions[device] = created
        lock.unlock()
        do {
            try relay.open(
                host: target.host,
                port: target.port,
                remoteID: device,
                localID: presence() ?? UUID(),
                display: display,
                onFrame: { [weak self] image, timestamp in
                    self?.encode(device: device, image: image, timestampUs: timestamp)
                },
                onStatus: { [weak self] text in
                    // A host can refuse the viewer by policy or by declining the screen.
                    if text.localizedCaseInsensitiveContains("declined") {
                        self?.reportError("permission", text)
                    }
                },
                onStopped: { [weak self] in
                    self?.sessionStopped(device: device)
                }
            )
        } catch {
            removeSession(device: device)
            reportError("core", error.localizedDescription)
            return nil
        }
        return withLock { $0[device] } ?? created
    }

    private func startScreen(device: UUID, value: [String: Any]) {
        let virtual = value["virtual"] as? Bool ?? false
        let width = max(640, min(3840, (value["width"] as? NSNumber)?.intValue ?? 1920)) & ~1
        let height = max(360, min(2160, (value["height"] as? NSNumber)?.intValue ?? 1080)) & ~1
        let fps = max(1, min(120, (value["fps"] as? NSNumber)?.intValue ?? 60))
        guard ensureSession(device: device, display: virtual ? (width, height) : nil) != nil else { return }
        lock.lock()
        guard var current = sessions[device] else {
            lock.unlock()
            return
        }
        current.screen = true
        current.screenWidth = width
        current.screenHeight = height
        current.screenFps = fps
        current.encoder?.invalidate()
        current.encoder = makeEncoder(width: width, height: height, fps: fps)
        sessions[device] = current
        lock.unlock()
    }

    private func makeEncoder(width: Int, height: Int, fps: Int) -> WebH264Encoder? {
        let bitrate = max(1_500_000, Int(Double(width) * Double(height) * Double(fps) * 0.064))
        do {
            let encoder = try WebH264Encoder(width: width, height: height, fps: fps, bitrate: bitrate) { [weak self] data, timestamp, keyframe in
                self?.sendFrame(data, timestamp, keyframe, UInt16(clamping: width), UInt16(clamping: height), UInt16(clamping: fps))
            }
            encoder.onFailure = { [weak self] _ in self?.reportError("no_encoder", "The H.264 encoder could not start.") }
            return encoder
        } catch {
            reportError("no_encoder", error.localizedDescription)
            return nil
        }
    }

    private func updateScreen(device: UUID, value: [String: Any]) {
        let width = max(640, min(3840, (value["width"] as? NSNumber)?.intValue ?? 1920)) & ~1
        let height = max(360, min(2160, (value["height"] as? NSNumber)?.intValue ?? 1080)) & ~1
        let fps = max(1, min(120, (value["fps"] as? NSNumber)?.intValue ?? 60))
        lock.lock()
        guard var current = sessions[device], current.screen else {
            lock.unlock()
            return
        }
        current.screenWidth = width
        current.screenHeight = height
        current.screenFps = fps
        current.encoder?.invalidate()
        current.encoder = makeEncoder(width: width, height: height, fps: fps)
        sessions[device] = current
        lock.unlock()
    }

    private func encode(device: UUID, image: CVPixelBuffer, timestampUs: UInt64) {
        lock.lock()
        let encoder = sessions[device]?.encoder
        lock.unlock()
        encoder?.encode(image, timestampUs: timestampUs)
    }

    private func stopScreen(device: UUID) {
        lock.lock()
        sessions[device]?.screen = false
        let encoder = sessions[device]?.encoder
        sessions[device]?.encoder = nil
        let empty = sessions[device].map { !$0.screen && !$0.inputActive } ?? false
        let removed = empty ? sessions.removeValue(forKey: device) : nil
        lock.unlock()
        encoder?.invalidate()
        removed?.relay.close()
    }

    public func stopAllScreens() {
        lock.lock()
        var removed: [Session] = []
        for (device, var session) in sessions {
            session.screen = false
            session.encoder?.invalidate()
            session.encoder = nil
            if !session.inputActive {
                removed.append(session)
                sessions.removeValue(forKey: device)
            } else {
                sessions[device] = session
            }
        }
        lock.unlock()
        for session in removed {
            session.relay.close()
        }
    }

    private func sessionStopped(device: UUID) {
        let removed = removeSession(device: device)
        if removed != nil {
            reportError("session", "The other computer stopped sharing.")
        }
    }

    @discardableResult
    private func removeSession(device: UUID) -> Session? {
        lock.lock()
        let removed = sessions.removeValue(forKey: device)
        lock.unlock()
        removed?.encoder?.invalidate()
        removed?.input.stop()
        removed?.relay.close()
        return removed
    }

    public func stopAll() {
        lock.lock()
        let all = sessions
        sessions.removeAll()
        lock.unlock()
        for session in all.values {
            session.encoder?.invalidate()
            session.input.stop()
            session.relay.close()
        }
    }
}

/// Routes WebInputController events to a remote NXRD viewer instead of this Mac's input APIs.
private final class DesktopRelayInjector: WebInputInjector {
    private let relay: DesktopRelay

    init(relay: DesktopRelay) {
        self.relay = relay
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: 1, height: 1) }
    func isTrusted() -> Bool { true }
    func promptAccessibility() {}
    func currentPoint() -> CGPoint { CGPoint(x: 0.5, y: 0.5) }
    func move(to point: CGPoint, dragging: Int?) { relay.move(x: point.x, y: point.y) }
    func button(at point: CGPoint, button: Int, down: Bool) { relay.button(button, down: down, x: point.x, y: point.y) }
    func scroll(deltaX: Double, deltaY: Double) { relay.scroll(deltaX: deltaX, deltaY: deltaY) }
    func key(code: UInt16, down: Bool, flags: CGEventFlags) { relay.key(code: code, down: down, flags: flags) }

    func text(_ text: String) {
        for character in text {
            if character == "\n" || character == "\r" {
                relay.key(code: UInt16(kVK_Return), down: true)
                relay.key(code: UInt16(kVK_Return), down: false)
                continue
            }
            if character == "\t" {
                relay.key(code: UInt16(kVK_Tab), down: true)
                relay.key(code: UInt16(kVK_Tab), down: false)
                continue
            }
            guard let mapped = DesktopTextKeys.key(for: character) else { continue }
            let flags: CGEventFlags = mapped.shift ? .maskShift : []
            relay.key(code: mapped.code, down: true, flags: flags)
            relay.key(code: mapped.code, down: false, flags: flags)
        }
    }
}

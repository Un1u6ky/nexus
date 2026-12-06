import AppKit
import Carbon
import OSLog
import NexusCore
import NexusRemoteDesktop

@MainActor
public final class PhoneTrackpad {
    private var magnifying: (peer: UUID, point: CGPoint)?
    private var held = [UInt8: UUID]()
    private var timers = [UUID: Task<Void, Never>]()
    private var lastTap: (peer: UUID, point: CGPoint, time: TimeInterval)?
    public init() {}

    public func releaseDisabled(where disabled: (UUID) -> Bool) {
        var owners = Set(held.values)
        if let magnifying { owners.insert(magnifying.peer) }
        for owner in owners where disabled(owner) { release(owner) }
    }

    public func release(_ peer: UUID) {
        finishMagnifying(peer)
        if lastTap?.peer == peer { lastTap = nil }
        timers.removeValue(forKey: peer)?.cancel()
        let position = CGEvent(source: nil)?.location ?? .zero
        for (button, owner) in held where owner == peer {
            DesktopControl.postButton(at: position, button: button, down: false)
            held.removeValue(forKey: button)
        }
    }

    public func receive(_ input: InputMessage, from peer: UUID) {
        guard let point = CGEvent(source: nil)?.location else { return }
        switch input.kind {
        case "move":
            guard let dx = input.dx, let dy = input.dy else { return }
            let frames = NSScreen.screens.compactMap { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) }
            }
            let target = Self.constrained(CGPoint(x: point.x + dx, y: point.y + dy), to: frames)
            DesktopControl.move(to: target, dragging: held.first(where: { $0.value == peer })?.key,
                                delta: CGPoint(x: target.x - point.x, y: target.y - point.y))
        case "button", "click":
            guard let name = input.button, let button = ["left": UInt8(0), "right": 1, "middle": 2][name] else { return }
            if input.kind == "click" {
                guard held[button] == nil else { return }
                let count = max(1, min(2, input.count ?? 1))
                let now = ProcessInfo.processInfo.systemUptime
                let continuesClick = button == 0 && count == 1 && lastTap.map {
                    $0.peer == peer && now - $0.time <= NSEvent.doubleClickInterval &&
                    hypot(point.x - $0.point.x, point.y - $0.point.y) <= 4
                } == true
                lastTap = button == 0 && count == 1 && !continuesClick ? (peer, point, now) : nil
                for index in 1...count {
                    let count = continuesClick ? 2 : index
                    for down in [true, false] { DesktopControl.postButton(at: point, button: button, down: down, count: Int64(count)) }
                }
            } else if input.down == true, held[button] == nil {
                lastTap = nil
                if DesktopControl.postButton(at: point, button: button, down: true) { held[button] = peer }
            } else if input.down == false, held[button] == peer {
                DesktopControl.postButton(at: point, button: button, down: false)
                held.removeValue(forKey: button)
            }
        case "scroll":
            DesktopControl.scroll(delta: Int32(-(input.dy ?? 0).rounded()), horizontal: Int32(-(input.dx ?? 0).rounded()))
        case "magnify":
            guard let scale = input.scale else { return }
            if let owner = magnifying?.peer, owner != peer { finishMagnifying(owner) }
            if magnifying == nil {
                magnifying = (peer, point)
                TrackpadMagnification.post(.began, at: point)
            }
            if let magnifying { TrackpadMagnification.post(.changed, delta: scale - 1, at: magnifying.point) }
        case "magnify-end":
            finishMagnifying(peer)
        case "space":
            guard let direction = input.direction else { return }
            let arrow = CGKeyCode(direction == .next ? kVK_RightArrow : kVK_LeftArrow)
            Logger(subsystem: "local.nexus.macos", category: "Trackpad").debug("Received desktop switch")
            let controlHeld = CGEventSource.flagsState(.combinedSessionState).contains(.maskControl)
            if !controlHeld { DesktopControl.key(code: CGKeyCode(kVK_Control), down: true, flags: .maskControl) }
            // Mission Control expects the secondary-function flag carried by hardware arrow keys.
            for down in [true, false] { DesktopControl.key(code: arrow, down: down, flags: [.maskControl, .maskSecondaryFn]) }
            if !controlHeld { DesktopControl.key(code: CGKeyCode(kVK_Control), down: false, flags: []) }
        case "key":
            guard let key = InputKey(rawValue: input.key ?? "") else { return }
            for down in [true, false] { DesktopControl.key(code: key == .enter ? 36 : 51, down: down, flags: []) }
        case "text":
            for scalar in (input.text ?? "").unicodeScalars {
                let units = Array(String(scalar).utf16)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event.post(tap: .cghidEventTap)
                }
            }
        case "release": release(peer)
        default: return
        }
        timers.removeValue(forKey: peer)?.cancel()
        if held.values.contains(peer) || magnifying?.peer == peer {
            timers[peer] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled { self?.release(peer) }
            }
        }
    }

    private func finishMagnifying(_ peer: UUID) {
        guard let magnifying, magnifying.peer == peer else { return }
        TrackpadMagnification.post(.ended, at: magnifying.point)
        self.magnifying = nil
    }

    nonisolated static func constrained(_ point: CGPoint, to frames: [CGRect]) -> CGPoint {
        frames.map { frame in
            CGPoint(x: min(max(point.x, frame.minX), frame.maxX - 1), y: min(max(point.y, frame.minY), frame.maxY - 1))
        }.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) } ?? point
    }
}

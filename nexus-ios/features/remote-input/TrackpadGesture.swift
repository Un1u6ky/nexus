import Foundation

/// Tracks one contact sequence, from the first finger down to the last finger up.
/// A finger landing or lifting rebases the centroid without generating motion.
struct TrackpadGesture {
    private(set) var fingers = 0
    private var peak = 0
    private var start = CGPoint.zero
    private var previous = CGPoint.zero
    private var previousTime = 0.0
    private var began = 0.0
    private var moved = false
    private var pinching = false
    private var zoomSpan = 0.0
    var zoomEnabled = false
    private var spaceSent = false
    var windowSwitcher = false
    private(set) var switchingWindows = false
    private var switchX = 0.0
    private var dragging = false
    private var afterTap = false
    private var lastTap: (CGPoint, Double)?
    private(set) var scrollVelocity = CGPoint.zero

    mutating func contacts(_ count: Int, at point: CGPoint, time: Double, span: Double = 0) -> [InputMessage] {
        var events: [InputMessage] = []
        if pinching && count != 2 {
            events.append(.magnifyEnd)
            pinching = false
        }
        if switchingWindows && (count == 0 || count > 3) {
            events.append(.windowSwitch(count == 0 ? .commit : .cancel))
            switchingWindows = false
        }
        if count == 0 {
            if dragging { events.append(.button(.left, down: false)) }
            else if !moved, time - began < 0.45, (1...3).contains(peak) {
                let button: InputButton = peak == 1 ? .left : peak == 2 ? .right : .middle
                events.append(.click(button))
                if peak == 1 { lastTap = (start, time) }
            }
            fingers = 0
            return events
        }
        if fingers == 0 {
            began = time
            afterTap = lastTap.map { time - $0.1 < 0.3 && hypot(point.x - $0.0.x, point.y - $0.0.y) < 30 } ?? false
            lastTap = nil
            peak = 0
            dragging = false
            moved = false
            pinching = false
            spaceSent = false
            scrollVelocity = .zero
        }
        if count > 1, dragging {
            events.append(.button(.left, down: false))
            dragging = false
        }
        if count == 2 && fingers < 2 { zoomSpan = span }
        if count > peak {
            start = point
            peak = count
        }
        previous = point
        previousTime = time
        fingers = count
        return events
    }

    mutating func hold() -> [InputMessage] {
        guard fingers == 1, peak == 1, !moved, !dragging else { return [] }
        dragging = true
        return [.button(.left, down: true)]
    }

    mutating func motion(to point: CGPoint, time: Double, speed: Double, direction: Double, span: Double = 0) -> [InputMessage] {
        guard fingers > 0, fingers == peak else { return [] }
        let x = point.x - start.x, y = point.y - start.y
        if fingers == 2, zoomEnabled, span > 0, zoomSpan > 0 {
            let change = span - zoomSpan
            // Compare the movement of each finger to the motion of their midpoint.
            if !moved && abs(change) >= 16 && abs(change) / 2 > hypot(x, y) {
                pinching = true
                moved = true
            } else if !moved && abs(change) / 2 > hypot(x, y) {
                return []
            }
            if pinching {
                let scale = span / zoomSpan
                guard abs(scale - 1) >= 0.01 else { return [] }
                zoomSpan = span
                return [.magnify(scale: min(2, max(0.5, scale)))]
            }
        }
        guard moved || dragging || hypot(x, y) >= 6 else { return [] }
        moved = true
        let dx = point.x - previous.x, dy = point.y - previous.y
        let dt = max(1.0 / 240, time - previousTime)
        previous = point
        previousTime = time
        switch peak {
        case 1:
            var events: [InputMessage] = []
            if afterTap && !dragging { dragging = true; events.append(.button(.left, down: true)) }
            let gain = speed * (0.55 + min(2, hypot(dx, dy) / dt / 650))
            events.append(.move(dx * gain, dy * gain))
            return events
        case 2:
            scrollVelocity = CGPoint(x: dx * direction / dt, y: dy * direction / dt)
            return [.scroll(dx * direction, dy * direction)]
        case 3:
            if windowSwitcher {
                let travel = switchingWindows ? point.x - switchX : x
                guard abs(travel) >= 36, switchingWindows || abs(x) > abs(y) * 1.4 else { return [] }
                switchingWindows = true
                switchX = point.x
                return [.windowSwitch(travel < 0 ? .next : .previous)]
            }
            guard !spaceSent, abs(x) >= 36, abs(x) > abs(y) * 1.4 else { return [] }
            spaceSent = true
            return [.space(x < 0 ? .next : .previous)]
        default: return []
        }
    }

    func inertia(at time: Double) -> CGPoint {
        peak == 2 && moved && !pinching && time - previousTime < 0.12 ? scrollVelocity : .zero
    }

    mutating func cancel() -> [InputMessage] {
        var events: [InputMessage] = dragging ? [.button(.left, down: false)] : []
        if pinching { events.append(.magnifyEnd) }
        if switchingWindows { events.append(.windowSwitch(.cancel)) }
        let windowSwitcher = self.windowSwitcher
        let zoomEnabled = self.zoomEnabled
        self = TrackpadGesture()
        self.zoomEnabled = zoomEnabled
        self.windowSwitcher = windowSwitcher
        return events
    }
}

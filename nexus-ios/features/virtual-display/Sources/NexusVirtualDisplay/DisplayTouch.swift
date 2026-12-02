import Foundation

/// The numbers behind the iPhone as a display. No system calls, so the tests can check them.
enum DisplayPlan {
    /// The phone's screen in pixels, turned landscape and fitted to what the hosts accept: at most 3840×2160,
    /// at least 640×480, even numbers. `width` and `height` are the screen as it stands, in either orientation.
    static func size(width: Int, height: Int) -> (width: Int, height: Int) {
        let long = max(width, height)
        let short = min(width, height)
        guard long > 0, short > 0 else { return (1920, 1080) }
        let scale = min(1, 3840.0 / Double(long), 2160.0 / Double(short))
        // Multiples of 8, as Android needs for its hardware decoders: the same rule on every phone.
        return (
            width: max(640, Int((Double(long) * scale).rounded()) & ~7),
            height: max(480, Int((Double(short) * scale).rounded()) & ~7)
        )
    }

    /// Each IPv4 address the file session knows for a trusted computer that is online. Phones are left out.
    static func targets(_ computers: [(id: UUID, host: String)]) -> [(id: UUID, host: String)] {
        computers.flatMap { computer in
            computer.host.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter(isIPv4)
                .map { (id: computer.id, host: $0) }
        }
    }

    static func isIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        return octets.allSatisfy { octet in
            guard let value = UInt8(octet) else { return false }
            return String(value) == octet
        }
    }

    /// The Linux host reads a scroll that is a whole number of wheel notches (120) as notches, anything else as
    /// pixels. A finger scrolls by pixels, so it never sends an exact multiple of 120.
    static func scrollDelta(_ pixels: Int) -> Int16 {
        var value = max(-32_000, min(32_000, pixels))
        if value != 0, value % 120 == 0 { value += value > 0 ? -1 : 1 }
        return Int16(value)
    }
}

/// What a finger on the phone does to the computer's pointer.
enum TouchAction: Equatable {
    /// The pointer goes to this point of the view, in points from the top left.
    case move(x: Double, y: Double)
    /// Button 0 is the left one, 1 the right one, as in NXRD.
    case button(UInt8, down: Bool, x: Double, y: Double)
    /// Positive moves the content down, the way a finger drags it.
    case scroll(Int16)
    /// Three fingers: show or hide the bar with Disconnect.
    case menu
}

/// The phone's screen as a mouse. A tap clicks, a drag holds the left button, a hold of half a second is a right
/// click, two fingers scroll, and three fingers bring up the bar. The view feeds it touches; it says what to send.
struct TouchMouse {
    /// Points a finger may wander before a tap turns into a drag.
    static let slop = 10.0
    static let hold: TimeInterval = 0.5

    private enum Phase {
        case idle
        case pending(x: Double, y: Double, since: TimeInterval)
        case dragging
        case scrolling(y: Double)
        /// The gesture already did what it does; the rest of it is ignored until every finger is up.
        case done
    }

    private var phase = Phase.idle
    private var scrollRest = 0.0
    /// Device pixels per point, so a scroll follows the finger on the computer's picture.
    var scale = 3.0

    var isPending: Bool {
        if case .pending = phase { return true }
        return false
    }

    /// Fingers on the screen changed or moved. `x` and `y` are the middle of all fingers that are down.
    mutating func touches(_ fingers: Int, x: Double, y: Double, at time: TimeInterval) -> [TouchAction] {
        if fingers >= 3 {
            let actions = release(x: x, y: y)
            if case .done = phase { return actions }
            phase = .done
            return actions + [.menu]
        }
        if fingers == 2 {
            switch phase {
            case .scrolling(let last):
                scrollRest += (y - last) * scale
                phase = .scrolling(y: y)
                let whole = Int(scrollRest.rounded(.towardZero))
                guard whole != 0 else { return [] }
                scrollRest -= Double(whole)
                return [.scroll(DisplayPlan.scrollDelta(whole))]
            case .done:
                return []
            default:
                let actions = release(x: x, y: y)
                scrollRest = 0
                phase = .scrolling(y: y)
                return actions
            }
        }
        guard fingers == 1 else { return [] }
        switch phase {
        case .idle:
            phase = .pending(x: x, y: y, since: time)
            return [.move(x: x, y: y)]
        case .pending(let startX, let startY, _):
            guard hypot(x - startX, y - startY) > Self.slop else { return [] }
            phase = .dragging
            return [.button(0, down: true, x: startX, y: startY), .move(x: x, y: y)]
        case .dragging:
            return [.move(x: x, y: y)]
        case .scrolling, .done:
            // One finger left of a scroll: nothing until it is lifted too.
            return []
        }
    }

    /// Every finger is up.
    mutating func ended(x: Double, y: Double) -> [TouchAction] {
        defer { phase = .idle }
        switch phase {
        case .pending(let startX, let startY, _):
            return [.button(0, down: true, x: startX, y: startY), .button(0, down: false, x: startX, y: startY)]
        case .dragging:
            return [.move(x: x, y: y), .button(0, down: false, x: x, y: y)]
        default:
            return []
        }
    }

    /// Called a few times a second while a finger rests: a finger held still for half a second right-clicks.
    mutating func tick(at time: TimeInterval) -> [TouchAction] {
        guard case .pending(let x, let y, let since) = phase, time - since >= Self.hold else { return [] }
        phase = .done
        return [.button(1, down: true, x: x, y: y), .button(1, down: false, x: x, y: y)]
    }

    /// A drag in progress lets go of the button before the gesture becomes something else.
    private mutating func release(x: Double, y: Double) -> [TouchAction] {
        if case .dragging = phase {
            return [.button(0, down: false, x: x, y: y)]
        }
        return []
    }
}

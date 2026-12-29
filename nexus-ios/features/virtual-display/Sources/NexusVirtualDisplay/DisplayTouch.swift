import Foundation

/// The numbers behind the iPhone as a display. No system calls, so the tests can check them.
enum DisplayPlan {
    /// A probe reply can outlive a route change. A loopback relay belongs to
    /// one computer and port, even when several Macs share the same address.
    static func current(host: String, port: UInt16, addresses: String, directPort: UInt16?) -> Bool {
        guard addresses.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == host })
        else { return false }
        return host == "127.0.0.1" ? port == directPort : port == 47623
    }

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


/// Maps the physical USB HID usage of an iPad keyboard to the Mac virtual key code used by NXRD.
enum DisplayKeyboard {
    static func macCode(for usage: Int) -> UInt16? { codes[usage] }

    private static let codes: [Int: UInt16] = [
        4: 0, 5: 11, 6: 8, 7: 2, 8: 14, 9: 3, 10: 5, 11: 4, 12: 34, 13: 38,
        14: 40, 15: 37, 16: 46, 17: 45, 18: 31, 19: 35, 20: 12, 21: 15, 22: 1,
        23: 17, 24: 32, 25: 9, 26: 13, 27: 7, 28: 16, 29: 6,
        30: 18, 31: 19, 32: 20, 33: 21, 34: 23, 35: 22, 36: 26, 37: 28, 38: 25, 39: 29,
        40: 36, 41: 53, 42: 51, 43: 48, 44: 49, 45: 27, 46: 24, 47: 33, 48: 30,
        49: 42, 50: 10, 51: 41, 52: 39, 53: 50, 54: 43, 55: 47, 56: 44, 57: 57,
        58: 122, 59: 120, 60: 99, 61: 118, 62: 96, 63: 97, 64: 98, 65: 100,
        66: 101, 67: 109, 68: 103, 69: 111, 73: 114, 74: 115, 75: 116, 76: 117,
        77: 119, 78: 121, 79: 124, 80: 123, 81: 125, 82: 126,
        83: 71, 84: 75, 85: 67, 86: 78, 87: 69, 88: 76, 89: 83, 90: 84, 91: 85,
        92: 86, 93: 87, 94: 88, 95: 89, 96: 91, 97: 92, 98: 82, 99: 65, 103: 81,
        224: 59, 225: 56, 226: 58, 227: 55, 228: 62, 229: 60, 230: 61, 231: 54
    ]
}

import AppKit

enum TrackpadMagnification {
    enum Phase: Int64 {
        case began = 1
        case changed = 2
        case ended = 4
    }

    static func event(_ phase: Phase, delta: Double, at point: CGPoint) -> CGEvent? {
        // Quartz does not expose a public constructor for an AppKit magnify event.
        // These gesture fields encode the HID zoom subtype that AppKit reads.
        guard let event = CGEvent(source: nil),
              let gesture = CGEventType(rawValue: 29),
              let subtype = CGEventField(rawValue: 110),
              let amount = CGEventField(rawValue: 113),
              let gesturePhase = CGEventField(rawValue: 132) else { return nil }
        event.type = gesture
        event.location = point
        event.setIntegerValueField(subtype, value: 8)
        event.setIntegerValueField(gesturePhase, value: phase.rawValue)
        event.setDoubleValueField(amount, value: delta)
        return event
    }

    static func post(_ phase: Phase, delta: Double = 0, at point: CGPoint) {
        event(phase, delta: delta, at: point)?.post(tap: .cgSessionEventTap)
    }
}

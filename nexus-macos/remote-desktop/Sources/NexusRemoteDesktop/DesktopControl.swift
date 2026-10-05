import ApplicationServices
import CoreGraphics
import Foundation

enum DesktopControl {
    private static let source: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        return source
    }()

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func prompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    static func move(to point: CGPoint) {
        guard isTrusted else { return }
        if let moved = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            moved.post(tap: .cghidEventTap)
        }
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    static func click(at point: CGPoint, button: UInt8, down: Bool) {
        guard isTrusted else { return }
        move(to: point)
        let cgButton: CGMouseButton = button == 1 ? .right : .left
        let type: CGEventType
        switch (button, down) {
        case (1, true): type = .rightMouseDown
        case (1, false): type = .rightMouseUp
        case (_, true): type = .leftMouseDown
        default: type = .leftMouseUp
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
    }

    static func key(code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard isTrusted else { return }
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    static func scroll(delta: Int32) {
        guard isTrusted, delta != 0 else { return }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        event.post(tap: .cghidEventTap)
    }
}

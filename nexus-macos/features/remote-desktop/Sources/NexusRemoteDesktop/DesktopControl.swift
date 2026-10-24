import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

public enum KeyModifiers {
    static let shift: UInt8 = 1
    static let control: UInt8 = 2
    static let option: UInt8 = 4
    static let command: UInt8 = 8
    static let caps: UInt8 = 16
    public static let language: UInt16 = 0x3F

    public static func eventFlags(_ mask: UInt8) -> CGEventFlags {
        var flags = CGEventFlags()
        if mask & shift != 0 { flags.insert(.maskShift) }
        if mask & control != 0 { flags.insert(.maskControl) }
        if mask & option != 0 { flags.insert(.maskAlternate) }
        if mask & command != 0 { flags.insert(.maskCommand) }
        if mask & caps != 0 { flags.insert(.maskAlphaShift) }
        return flags
    }
}

private enum InputSources {
    static func selectNext() {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() else { return }
        let count = CFArrayGetCount(list)
        var enabled: [TISInputSource] = []
        for index in 0..<count {
            guard let pointer = CFArrayGetValueAtIndex(list, index) else { continue }
            let source = Unmanaged<TISInputSource>.fromOpaque(pointer).takeUnretainedValue()
            if keyboard(source) { enabled.append(source) }
        }
        guard enabled.count > 1 else { return }
        let currentID = identifier(current)
        let currentIndex = enabled.firstIndex { identifier($0) == currentID } ?? 0
        TISSelectInputSource(enabled[(currentIndex + 1) % enabled.count])
    }

    private static func identifier(_ source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func keyboard(_ source: TISInputSource) -> Bool {
        guard let category = TISGetInputSourceProperty(source, kTISPropertyInputSourceCategory) else { return false }
        let name = Unmanaged<CFString>.fromOpaque(category).takeUnretainedValue()
        if CFStringCompare(name, kTISCategoryKeyboardInputSource, []) != .compareEqualTo { return false }
        guard let select = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsSelectCapable) else { return false }
        return CFBooleanGetValue(unsafeBitCast(select, to: CFBoolean.self))
    }
}

public enum DesktopControl {
    private static let source: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        return source
    }()

    private static var buttonsDown: Set<UInt8> = []

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func prompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    static func move(to point: CGPoint) {
        guard isTrusted else { return }
        let cgButton: CGMouseButton
        let type: CGEventType
        if buttonsDown.contains(0) {
            cgButton = .left
            type = .leftMouseDragged
        } else if buttonsDown.contains(1) {
            cgButton = .right
            type = .rightMouseDragged
        } else {
            cgButton = .left
            type = .mouseMoved
        }
        if let moved = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) {
            moved.post(tap: .cghidEventTap)
        }
        placeCursor(at: point)
    }

    static func click(at point: CGPoint, button: UInt8, down: Bool) {
        guard isTrusted else { return }
        placeCursor(at: point)
        if down {
            buttonsDown.insert(button)
        }
        let cgButton: CGMouseButton = button == 1 ? .right : .left
        let type: CGEventType
        switch (button, down) {
        case (1, true): type = .rightMouseDown
        case (1, false): type = .rightMouseUp
        case (_, true): type = .leftMouseDown
        default: type = .leftMouseUp
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) else {
            if down { buttonsDown.remove(button) }
            return
        }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        if !down {
            buttonsDown.remove(button)
        }
    }

    private static func placeCursor(at point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    public static func key(code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard isTrusted else { return }
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    public static func selectNextLanguage() {
        // TISCreateInputSourceList asserts the main queue. The desktop host
        // reads input on a background thread, so a language switch from
        // Windows would trap there.
        DispatchQueue.main.async {
            InputSources.selectNext()
        }
    }

    static func scroll(delta: Int32) {
        guard isTrusted, delta != 0 else { return }
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        event.post(tap: .cghidEventTap)
    }
}

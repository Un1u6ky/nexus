import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import NexusRemoteDesktop

/// Where browser input is inserted. The app uses CGEvent; the tests use a recording fake.
public protocol WebInputInjector: AnyObject {
    var bounds: CGRect { get }
    func isTrusted() -> Bool
    func promptAccessibility()
    func currentPoint() -> CGPoint
    func move(to point: CGPoint, dragging: Int?)
    func button(at point: CGPoint, button: Int, down: Bool)
    func scroll(deltaX: Double, deltaY: Double)
    func key(code: UInt16, down: Bool, flags: CGEventFlags)
    func text(_ text: String)
}

/// CGEvent insertion for browser pointer, keyboard, touch and stylus input.
public final class CGEventInjector: WebInputInjector {
    public init() {}

    public var bounds: CGRect {
        CGDisplayBounds(CGMainDisplayID())
    }

    public func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public func currentPoint() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    public func move(to point: CGPoint, dragging: Int?) {
        DesktopControl.move(to: point, dragging: dragging.map { UInt8(clamping: $0) })
    }

    public func button(at point: CGPoint, button: Int, down: Bool) {
        DesktopControl.postButton(at: point, button: UInt8(clamping: button), down: down)
    }

    public func scroll(deltaX: Double, deltaY: Double) {
        guard deltaX != 0 || deltaY != 0 else { return }
        DesktopControl.scroll(delta: Int32(deltaY.rounded()), horizontal: Int32(deltaX.rounded()))
    }

    public func key(code: UInt16, down: Bool, flags: CGEventFlags) {
        DesktopControl.key(code: CGKeyCode(code), down: down, flags: flags)
    }

    public func text(_ text: String) {
        guard isTrusted(), !text.isEmpty else { return }
        var units = Array(text.utf16)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true), let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return }
        down.flags = []
        up.flags = []
        units.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: base)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: base)
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

/// Browser `KeyboardEvent.code` to the virtual key codes of this Mac.
public enum WebKeyMap {
    public static func code(for name: String) -> UInt16? {
        switch name {
        case "KeyA": UInt16(kVK_ANSI_A)
        case "KeyS": UInt16(kVK_ANSI_S)
        case "KeyD": UInt16(kVK_ANSI_D)
        case "KeyF": UInt16(kVK_ANSI_F)
        case "KeyH": UInt16(kVK_ANSI_H)
        case "KeyG": UInt16(kVK_ANSI_G)
        case "KeyZ": UInt16(kVK_ANSI_Z)
        case "KeyX": UInt16(kVK_ANSI_X)
        case "KeyC": UInt16(kVK_ANSI_C)
        case "KeyV": UInt16(kVK_ANSI_V)
        case "KeyB": UInt16(kVK_ANSI_B)
        case "KeyQ": UInt16(kVK_ANSI_Q)
        case "KeyW": UInt16(kVK_ANSI_W)
        case "KeyE": UInt16(kVK_ANSI_E)
        case "KeyR": UInt16(kVK_ANSI_R)
        case "KeyY": UInt16(kVK_ANSI_Y)
        case "KeyT": UInt16(kVK_ANSI_T)
        case "KeyO": UInt16(kVK_ANSI_O)
        case "KeyU": UInt16(kVK_ANSI_U)
        case "KeyI": UInt16(kVK_ANSI_I)
        case "KeyP": UInt16(kVK_ANSI_P)
        case "KeyL": UInt16(kVK_ANSI_L)
        case "KeyJ": UInt16(kVK_ANSI_J)
        case "KeyK": UInt16(kVK_ANSI_K)
        case "KeyN": UInt16(kVK_ANSI_N)
        case "KeyM": UInt16(kVK_ANSI_M)
        case "Digit0": UInt16(kVK_ANSI_0)
        case "Digit1": UInt16(kVK_ANSI_1)
        case "Digit2": UInt16(kVK_ANSI_2)
        case "Digit3": UInt16(kVK_ANSI_3)
        case "Digit4": UInt16(kVK_ANSI_4)
        case "Digit5": UInt16(kVK_ANSI_5)
        case "Digit6": UInt16(kVK_ANSI_6)
        case "Digit7": UInt16(kVK_ANSI_7)
        case "Digit8": UInt16(kVK_ANSI_8)
        case "Digit9": UInt16(kVK_ANSI_9)
        case "Minus": UInt16(kVK_ANSI_Minus)
        case "Equal": UInt16(kVK_ANSI_Equal)
        case "BracketLeft": UInt16(kVK_ANSI_LeftBracket)
        case "BracketRight": UInt16(kVK_ANSI_RightBracket)
        case "Backslash": UInt16(kVK_ANSI_Backslash)
        case "Semicolon": UInt16(kVK_ANSI_Semicolon)
        case "Quote": UInt16(kVK_ANSI_Quote)
        case "Backquote": UInt16(kVK_ANSI_Grave)
        case "Comma": UInt16(kVK_ANSI_Comma)
        case "Period": UInt16(kVK_ANSI_Period)
        case "Slash": UInt16(kVK_ANSI_Slash)
        case "Space": UInt16(kVK_Space)
        case "Enter": UInt16(kVK_Return)
        case "NumpadEnter": UInt16(kVK_ANSI_KeypadEnter)
        case "Tab": UInt16(kVK_Tab)
        case "Backspace": UInt16(kVK_Delete)
        case "Escape": UInt16(kVK_Escape)
        case "Delete": UInt16(kVK_ForwardDelete)
        case "Home": UInt16(kVK_Home)
        case "End": UInt16(kVK_End)
        case "PageUp": UInt16(kVK_PageUp)
        case "PageDown": UInt16(kVK_PageDown)
        case "ArrowLeft": UInt16(kVK_LeftArrow)
        case "ArrowRight": UInt16(kVK_RightArrow)
        case "ArrowUp": UInt16(kVK_UpArrow)
        case "ArrowDown": UInt16(kVK_DownArrow)
        case "ShiftLeft": UInt16(kVK_Shift)
        case "ShiftRight": UInt16(kVK_RightShift)
        case "ControlLeft": UInt16(kVK_Control)
        case "ControlRight": UInt16(kVK_RightControl)
        case "AltLeft": UInt16(kVK_Option)
        case "AltRight": UInt16(kVK_RightOption)
        case "MetaLeft": UInt16(kVK_Command)
        case "MetaRight": UInt16(kVK_RightCommand)
        case "CapsLock": UInt16(kVK_CapsLock)
        case "F1": UInt16(kVK_F1)
        case "F2": UInt16(kVK_F2)
        case "F3": UInt16(kVK_F3)
        case "F4": UInt16(kVK_F4)
        case "F5": UInt16(kVK_F5)
        case "F6": UInt16(kVK_F6)
        case "F7": UInt16(kVK_F7)
        case "F8": UInt16(kVK_F8)
        case "F9": UInt16(kVK_F9)
        case "F10": UInt16(kVK_F10)
        case "F11": UInt16(kVK_F11)
        case "F12": UInt16(kVK_F12)
        case "Numpad0": UInt16(kVK_ANSI_Keypad0)
        case "Numpad1": UInt16(kVK_ANSI_Keypad1)
        case "Numpad2": UInt16(kVK_ANSI_Keypad2)
        case "Numpad3": UInt16(kVK_ANSI_Keypad3)
        case "Numpad4": UInt16(kVK_ANSI_Keypad4)
        case "Numpad5": UInt16(kVK_ANSI_Keypad5)
        case "Numpad6": UInt16(kVK_ANSI_Keypad6)
        case "Numpad7": UInt16(kVK_ANSI_Keypad7)
        case "Numpad8": UInt16(kVK_ANSI_Keypad8)
        case "Numpad9": UInt16(kVK_ANSI_Keypad9)
        case "NumpadAdd": UInt16(kVK_ANSI_KeypadPlus)
        case "NumpadSubtract": UInt16(kVK_ANSI_KeypadMinus)
        case "NumpadMultiply": UInt16(kVK_ANSI_KeypadMultiply)
        case "NumpadDivide": UInt16(kVK_ANSI_KeypadDivide)
        case "NumpadDecimal": UInt16(kVK_ANSI_KeypadDecimal)
        default: nil
        }
    }

    public static func flags(_ modifiers: [String]) -> CGEventFlags {
        var flags = CGEventFlags()
        for raw in modifiers {
            switch raw.lowercased() {
            case "shift": flags.insert(.maskShift)
            case "control", "ctrl": flags.insert(.maskControl)
            case "alt", "option": flags.insert(.maskAlternate)
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "caps", "capslock": flags.insert(.maskAlphaShift)
            default: break
            }
        }
        return flags
    }
}

/// Validates and inserts the remote-input JSON the core forwards from a browser. Releases held buttons
/// and keys after two seconds without events, on stop, and on disconnect.
public final class WebInputController: @unchecked Sendable {
    public var onError: ((String, String) -> Void)?
    private let injector: WebInputInjector
    private let idleTimeout: TimeInterval
    private let queue = DispatchQueue(label: "nexus.web.input")
    private var active = false
    private var heldButtons: Set<Int> = []
    private var heldKeys: Set<UInt16> = []
    private var syntheticControl = false
    private var pointer = CGPoint(x: 0.5, y: 0.5)
    private var idleTimer: DispatchWorkItem?
    private var reportedTrust = false

    public init(injector: WebInputInjector = CGEventInjector(), idleTimeout: TimeInterval = 2.0) {
        self.injector = injector
        self.idleTimeout = idleTimeout
    }

    public func handle(_ json: String) {
        queue.sync {
            self.handleLocked(json)
        }
    }

    public var isActive: Bool {
        queue.sync { active }
    }

    public func stop() {
        queue.sync {
            self.releaseAllLocked()
            self.active = false
            self.idleTimer?.cancel()
            self.idleTimer = nil
        }
    }

    private func handleLocked(_ json: String) {
        guard let data = json.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let kind = value["kind"] as? String else { return }
        if kind == "control" {
            switch value["action"] as? String {
            case "start":
                active = true
                reportedTrust = false
            case "stop":
                releaseAllLocked()
                active = false
                idleTimer?.cancel()
                idleTimer = nil
            case "release":
                releaseAllLocked()
            default:
                break
            }
            return
        }
        guard active else { return }
        guard trusted() else { return }
        switch kind {
        case "pointer":
            guard let action = value["action"] as? String else { return }
            let point = normalizedPoint(value["x"], value["y"])
            pointer = point
            let screen = CGPoint(x: injector.bounds.minX + point.x * injector.bounds.width, y: injector.bounds.minY + point.y * injector.bounds.height)
            switch action {
            case "move":
                injector.move(to: screen, dragging: heldButtons.sorted().first)
            case "button":
                guard let button = (value["button"] as? NSNumber)?.intValue, (0...4).contains(button), let pressed = value["pressed"] as? Bool else { return }
                if pressed {
                    heldButtons.insert(button)
                } else {
                    heldButtons.remove(button)
                }
                injector.button(at: screen, button: button, down: pressed)
            case "wheel":
                let delta = (value["delta"] as? NSNumber)?.doubleValue ?? 0
                let deltaX = (value["deltaX"] as? NSNumber)?.doubleValue ?? 0
                injector.scroll(deltaX: deltaX * 10, deltaY: delta * 10)
            default:
                break
            }
            resetIdleTimer()
        case "key":
            guard let action = value["action"] as? String else { return }
            let modifiers = (value["modifiers"] as? [String]) ?? []
            switch action {
            case "down", "up":
                guard let name = value["code"] as? String, let code = WebKeyMap.code(for: name) else { return }
                let down = action == "down"
                let flags = WebKeyMap.flags(modifiers)
                // Mission Control and Spaces listen for hardware arrow combinations: Control must be held
                // for real and the arrow carries the secondary-function flag, as PhoneTrackpad does.
                let arrowCodes: Set<UInt16> = [UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow), UInt16(kVK_UpArrow), UInt16(kVK_DownArrow)]
                if arrowCodes.contains(code), flags.contains(.maskControl) {
                    var effective = flags
                    effective.insert(.maskSecondaryFn)
                    if down {
                        if !heldKeys.contains(UInt16(kVK_Control)) && !syntheticControl {
                            syntheticControl = true
                            injector.key(code: UInt16(kVK_Control), down: true, flags: .maskControl)
                        }
                        heldKeys.insert(code)
                        injector.key(code: code, down: true, flags: effective)
                    } else {
                        heldKeys.remove(code)
                        injector.key(code: code, down: false, flags: effective)
                        if syntheticControl {
                            syntheticControl = false
                            injector.key(code: UInt16(kVK_Control), down: false, flags: [])
                        }
                    }
                } else {
                    if down { heldKeys.insert(code) } else { heldKeys.remove(code) }
                    injector.key(code: code, down: down, flags: flags)
                }
            case "text":
                guard let text = value["text"] as? String, !text.isEmpty else { return }
                injector.text(text)
            default:
                break
            }
            resetIdleTimer()
        default:
            break
        }
    }

    private func trusted() -> Bool {
        if injector.isTrusted() { return true }
        if !reportedTrust {
            reportedTrust = true
            injector.promptAccessibility()
            onError?("no_accessibility", "Accessibility permission is required to control this Mac.")
        }
        return false
    }

    private func normalizedPoint(_ x: Any?, _ y: Any?) -> CGPoint {
        let rawX = (x as? NSNumber)?.doubleValue ?? Double(pointer.x)
        let rawY = (y as? NSNumber)?.doubleValue ?? Double(pointer.y)
        return CGPoint(x: min(1, max(0, rawX)), y: min(1, max(0, rawY)))
    }

    private func resetIdleTimer() {
        idleTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.releaseAllLocked()
            self.idleTimer = nil
        }
        idleTimer = work
        queue.asyncAfter(deadline: .now() + idleTimeout, execute: work)
    }

    private func releaseAllLocked() {
        let point = CGPoint(x: injector.bounds.minX + pointer.x * injector.bounds.width, y: injector.bounds.minY + pointer.y * injector.bounds.height)
        if injector.isTrusted() {
            for button in heldButtons {
                injector.button(at: point, button: button, down: false)
            }
            for code in heldKeys {
                injector.key(code: code, down: false, flags: [])
            }
            if syntheticControl {
                injector.key(code: UInt16(kVK_Control), down: false, flags: [])
            }
        }
        heldButtons.removeAll()
        heldKeys.removeAll()
        syntheticControl = false
    }
}

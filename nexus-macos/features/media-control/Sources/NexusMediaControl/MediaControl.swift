import AppKit
import ApplicationServices
import NexusCore

/// The media keys of an Apple keyboard. Whatever app plays sound on this Mac reacts to them: Music,
/// Spotify, a browser tab. macOS tells no app what is playing, so the remote shows only the buttons.
public enum MediaKeys {
    /// NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT, NX_KEYTYPE_PREVIOUS from IOKit's ev_keymap.h.
    public static func code(for action: String) -> Int32? {
        switch action {
        case "play-pause": return 16
        case "next": return 17
        case "previous": return 18
        default: return nil
        }
    }

    /// The event's data1: the key in the high half, the down or up flag in the low.
    public static func data1(code: Int32, down: Bool) -> Int {
        Int((code << 16) | ((down ? 0xA : 0xB) << 8))
    }

    /// Presses the key. The answer says what went wrong, or nil.
    public static func press(_ action: String) -> String? {
        guard let code = code(for: action) else { return String(localized: "Unknown media key.") }
        guard AXIsProcessTrusted() else {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            return String(localized: "Nexus needs Accessibility to press the media keys.")
        }
        for down in [true, false] {
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1(code: code, down: down),
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        return nil
    }
}

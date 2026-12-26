import Carbon
import CoreGraphics
import CoreVideo
import Foundation

/// Headless remote-desktop viewer used by Nexus Web when a browser views or controls another computer.
/// Text input is mapped to physical Mac key codes so both Latin and Russian layouts work.
public final class DesktopRelay {
    private let viewer = DesktopViewer()
    private let lock = NSLock()
    private var closed = false

    public init(publicKey: Data?, agree: @escaping (UUID, Data) -> Data?) {
        viewer.setIdentity(publicKey: publicKey, agree: agree)
    }

    public func open(
        host: String,
        port: UInt16,
        remoteID: UUID,
        localID: UUID,
        display: (width: Int, height: Int)? = nil,
        onFrame: @escaping (CVPixelBuffer, UInt64) -> Void,
        onStatus: @escaping (String) -> Void,
        onStopped: @escaping () -> Void
    ) throws {
        lock.lock()
        closed = false
        lock.unlock()
        viewer.localID = localID
        viewer.onDecoded = onFrame
        viewer.onStatus = onStatus
        viewer.onStopped = onStopped
        try viewer.open(host: host, port: port, remoteID: remoteID, display: display)
    }

    public func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        if !wasClosed {
            viewer.onDecoded = nil
            viewer.close()
        }
        lock.unlock()
    }

    public func move(x: CGFloat, y: CGFloat) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        viewer.move(viewX: x, viewY: y, viewWidth: 1, viewHeight: 1)
    }

    public func button(_ button: Int, down: Bool, x: CGFloat, y: CGFloat) {
        guard (0...4).contains(button) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        viewer.button(UInt8(button), down: down, viewX: x, viewY: y, viewWidth: 1, viewHeight: 1)
    }

    public func key(code: UInt16, down: Bool, flags: CGEventFlags = []) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        var mask: UInt8 = 0
        if flags.contains(.maskShift) { mask |= KeyModifiers.shift }
        if flags.contains(.maskControl) { mask |= KeyModifiers.control }
        if flags.contains(.maskAlternate) { mask |= KeyModifiers.option }
        if flags.contains(.maskCommand) { mask |= KeyModifiers.command }
        if flags.contains(.maskAlphaShift) { mask |= KeyModifiers.caps }
        viewer.key(code, down: down, modifiers: mask)
    }

    public func scroll(deltaX: Double, deltaY: Double) {
        guard deltaX != 0 || deltaY != 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        viewer.scroll(Int16(clamping: Int(deltaY.rounded())))
    }
}

/// Maps browser text input to physical key codes. Latin and Russian letters share key positions.
public enum DesktopTextKeys {
    private static let shiftedSymbols: [Character: (UInt16, Bool)] = [
        "!": (UInt16(kVK_ANSI_1), true), "@": (UInt16(kVK_ANSI_2), true), "#": (UInt16(kVK_ANSI_3), true),
        "$": (UInt16(kVK_ANSI_4), true), "%": (UInt16(kVK_ANSI_5), true), "^": (UInt16(kVK_ANSI_6), true),
        "&": (UInt16(kVK_ANSI_7), true), "*": (UInt16(kVK_ANSI_8), true), "(": (UInt16(kVK_ANSI_9), true),
        ")": (UInt16(kVK_ANSI_0), true), "_": (UInt16(kVK_ANSI_Minus), true), "+": (UInt16(kVK_ANSI_Equal), true),
        "{": (UInt16(kVK_ANSI_LeftBracket), true), "}": (UInt16(kVK_ANSI_RightBracket), true),
        "|": (UInt16(kVK_ANSI_Backslash), true), ":": (UInt16(kVK_ANSI_Semicolon), true),
        "\"": (UInt16(kVK_ANSI_Quote), true), "<": (UInt16(kVK_ANSI_Comma), true),
        ">": (UInt16(kVK_ANSI_Period), true), "?": (UInt16(kVK_ANSI_Slash), true),
        "~": (UInt16(kVK_ANSI_Grave), true), "№": (UInt16(kVK_ANSI_3), true),
    ]

    private static let characters: [Character: (UInt16, Bool)] = {
        var map = shiftedSymbols
        let latin: [Character: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
            "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
            "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
            "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        ]
        for (character, code) in latin {
            map[character] = (UInt16(code), false)
            map[Character(String(character).uppercased())] = (UInt16(code), true)
        }
        let russian: [(Character, UInt16)] = [
            ("й", UInt16(kVK_ANSI_Q)), ("ц", UInt16(kVK_ANSI_W)), ("у", UInt16(kVK_ANSI_E)),
            ("к", UInt16(kVK_ANSI_R)), ("е", UInt16(kVK_ANSI_T)), ("н", UInt16(kVK_ANSI_Y)),
            ("г", UInt16(kVK_ANSI_U)), ("ш", UInt16(kVK_ANSI_I)), ("щ", UInt16(kVK_ANSI_O)),
            ("з", UInt16(kVK_ANSI_P)), ("х", UInt16(kVK_ANSI_LeftBracket)), ("ъ", UInt16(kVK_ANSI_RightBracket)),
            ("ф", UInt16(kVK_ANSI_A)), ("ы", UInt16(kVK_ANSI_S)), ("в", UInt16(kVK_ANSI_D)),
            ("а", UInt16(kVK_ANSI_F)), ("п", UInt16(kVK_ANSI_G)), ("р", UInt16(kVK_ANSI_H)),
            ("о", UInt16(kVK_ANSI_J)), ("л", UInt16(kVK_ANSI_K)), ("д", UInt16(kVK_ANSI_L)),
            ("ж", UInt16(kVK_ANSI_Semicolon)), ("э", UInt16(kVK_ANSI_Quote)), ("я", UInt16(kVK_ANSI_Z)),
            ("ч", UInt16(kVK_ANSI_X)), ("с", UInt16(kVK_ANSI_C)), ("м", UInt16(kVK_ANSI_V)),
            ("и", UInt16(kVK_ANSI_B)), ("т", UInt16(kVK_ANSI_N)), ("ь", UInt16(kVK_ANSI_M)),
            ("б", UInt16(kVK_ANSI_Comma)), ("ю", UInt16(kVK_ANSI_Period)), ("ё", UInt16(kVK_ANSI_Grave)),
        ]
        for (character, code) in russian {
            map[character] = (code, false)
            map[Character(String(character).uppercased())] = (code, true)
        }
        for character in usKeys.keys where character != " " {
            if let code = keyCode(forUS: character) {
                map[character] = (code, false)
            }
        }
        map[" "] = (UInt16(kVK_Space), false)
        map["\t"] = (UInt16(kVK_Tab), false)
        map["\n"] = (UInt16(kVK_Return), false)
        return map
    }()

    private static let usKeys: [Character: UInt16] = [
        "0": UInt16(kVK_ANSI_0), "1": UInt16(kVK_ANSI_1), "2": UInt16(kVK_ANSI_2),
        "3": UInt16(kVK_ANSI_3), "4": UInt16(kVK_ANSI_4), "5": UInt16(kVK_ANSI_5),
        "6": UInt16(kVK_ANSI_6), "7": UInt16(kVK_ANSI_7), "8": UInt16(kVK_ANSI_8),
        "9": UInt16(kVK_ANSI_9), "-": UInt16(kVK_ANSI_Minus), "=": UInt16(kVK_ANSI_Equal),
        "[": UInt16(kVK_ANSI_LeftBracket), "]": UInt16(kVK_ANSI_RightBracket),
        "\\": UInt16(kVK_ANSI_Backslash), ";": UInt16(kVK_ANSI_Semicolon),
        "'": UInt16(kVK_ANSI_Quote), ",": UInt16(kVK_ANSI_Comma),
        ".": UInt16(kVK_ANSI_Period), "/": UInt16(kVK_ANSI_Slash),
        "`": UInt16(kVK_ANSI_Grave), " ": UInt16(kVK_Space),
    ]

    private static func keyCode(forUS character: Character) -> UInt16? {
        usKeys[character]
    }

    public static func key(for character: Character) -> (code: UInt16, shift: Bool)? {
        characters[character]
    }
}

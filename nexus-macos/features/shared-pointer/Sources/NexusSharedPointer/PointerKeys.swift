import Foundation

public enum PointerKeys {
    public static let language: UInt16 = 0x3F

    /// Shift+Option, Control+Space, and Command+Space become the globe key.
    public static func macWire(keyCode: UInt16, modifiers: UInt8) -> (code: UInt16, modifiers: UInt8) {
        let relevant = modifiers & 0x0F
        if keyCode == 0x31, relevant == 2 || relevant == 8 {
            return (language, 0)
        }
        let shiftOrOption = keyCode == 0x38 || keyCode == 0x3C || keyCode == 0x3A || keyCode == 0x3D
        if shiftOrOption, relevant == 1 | 4 {
            return (language, 0)
        }
        return (keyCode, modifiers)
    }
}

public enum PointerDrag {
    public static func offer(entered: Bool, buttonDown: Bool, paths: [String], neighbor: UUID?) -> (id: UUID, paths: [String])? {
        guard entered, buttonDown, let neighbor, !paths.isEmpty else { return nil }
        return (neighbor, paths)
    }
}

import AppKit
import CoreGraphics
import Foundation

public struct DesktopDisplay: Equatable, Identifiable {
    public var id: UInt32
    public var name: String
    public var width: Int
    public var height: Int
    public var primary: Bool

    public init(id: UInt32, name: String, width: Int, height: Int, primary: Bool) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.primary = primary
    }
}

public enum DesktopDisplays {
    /// The requested display, otherwise the main display, otherwise the first one.
    public static func choose(_ displays: [DesktopDisplay], id: UInt32) -> DesktopDisplay? {
        if let match = displays.first(where: { $0.id == id }) {
            return match
        }
        return displays.first(where: \.primary) ?? displays.first
    }

    public static func current() -> [DesktopDisplay] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let main = CGMainDisplayID()
        return ids.prefix(Int(count)).enumerated().map { index, id in
            let screen = NSScreen.screens.first { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }
            let title = screen?.localizedName ?? "Display \(index + 1)"
            return DesktopDisplay(
                id: id,
                name: id == main ? "\(title) · main" : title,
                width: Int(CGDisplayPixelsWide(id)),
                height: Int(CGDisplayPixelsHigh(id)),
                primary: id == main
            )
        }
    }
}

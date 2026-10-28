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
            let modes = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode]) ?? []
            let native = modes.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            return DesktopDisplay(
                id: id,
                name: id == main ? "\(title) · main" : title,
                width: Int(native?.pixelWidth ?? CGDisplayPixelsWide(id)),
                height: Int(native?.pixelHeight ?? CGDisplayPixelsHigh(id)),
                primary: id == main
            )
        }
    }
}

public struct DesktopResolution: Equatable, Identifiable {
    public var width: Int
    public var height: Int
    public var label: String

    public var id: String { "\(width)x\(height)" }

    public init(width: Int, height: Int, label: String) {
        self.width = width
        self.height = height
        self.label = label
    }
}

public enum DesktopResolutions {
    /// Sizes that fit the selected screen. The largest is that screen, capped at 3840×2160.
    /// A 16:10 Mac uses 1280×800, 1920×1200 and 2560×1600. A 16:9 screen uses 720p, 1080p, 2K and 4K.
    public static func choices(width: Int, height: Int) -> [DesktopResolution] {
        guard width >= 2, height >= 2 else { return [] }
        let screen = capped(width: width, height: height)
        let longSide = max(screen.width, screen.height)
        let shortSide = min(screen.width, screen.height)
        let aspect = Double(longSide) / Double(max(shortSide, 1))
        var sizes: [(Int, Int)] = []
        if abs(aspect - 1.6) / 1.6 <= 0.08 {
            sizes = standard([(1280, 800), (1920, 1200), (2560, 1600), (3840, 2400)], screen: screen)
        } else if abs(aspect - (16.0 / 9.0)) / (16.0 / 9.0) <= 0.08 {
            sizes = standard([(1280, 720), (1920, 1080), (2560, 1440), (3840, 2160)], screen: screen)
        } else {
            var sawMinimum = false
            for step in [1280, 1920, 2560, 3840] where step < longSide {
                let size = fitted(longSide: step, screenWidth: screen.width, screenHeight: screen.height)
                if min(size.width, size.height) >= 720, size.width <= screen.width, size.height <= screen.height {
                    sizes.append((size.width, size.height))
                    if step == 1280 {
                        sawMinimum = true
                    }
                }
            }
            if !sawMinimum, shortSide >= 720 {
                let floorLong = max(2, Int((720.0 * Double(longSide) / Double(shortSide)).rounded()) & ~1)
                if floorLong < longSide {
                    let size = fitted(longSide: floorLong, screenWidth: screen.width, screenHeight: screen.height)
                    if min(size.width, size.height) >= 720 {
                        sizes.append((size.width, size.height))
                    }
                }
            }
        }
        sizes.append((screen.width, screen.height))
        var unique: [(Int, Int)] = []
        for size in sizes where !unique.contains(where: { $0.0 == size.0 && $0.1 == size.1 }) {
            unique.append(size)
        }
        unique.sort { $0.0 * $0.1 < $1.0 * $1.1 }
        return unique.map { DesktopResolution(width: $0.0, height: $0.1, label: label(width: $0.0, height: $0.1)) }
    }

    public static func choose(_ choices: [DesktopResolution], width: Int, height: Int) -> DesktopResolution? {
        if let match = choices.first(where: { $0.width == width && $0.height == height }) {
            return match
        }
        return choices.last
    }

    static func capped(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = min(1.0, 3840.0 / Double(max(width, 1)), 2160.0 / Double(max(height, 1)))
        return (
            max(2, Int((Double(width) * scale).rounded()) & ~1),
            max(2, Int((Double(height) * scale).rounded()) & ~1)
        )
    }

    private static func standard(_ presets: [(Int, Int)], screen: (width: Int, height: Int)) -> [(Int, Int)] {
        let landscape = screen.width >= screen.height
        var sizes: [(Int, Int)] = []
        for preset in presets {
            let width = landscape ? preset.0 : preset.1
            let height = landscape ? preset.1 : preset.0
            if width <= screen.width, height <= screen.height, min(width, height) >= 720 {
                sizes.append((width, height))
            }
        }
        return sizes
    }

    private static func fitted(longSide: Int, screenWidth: Int, screenHeight: Int) -> (width: Int, height: Int) {
        if screenWidth >= screenHeight {
            let width = max(2, longSide & ~1)
            let height = max(2, Int((Double(width) * Double(screenHeight) / Double(screenWidth)).rounded()) & ~1)
            return (width, height)
        }
        let height = max(2, longSide & ~1)
        let width = max(2, Int((Double(height) * Double(screenWidth) / Double(screenHeight)).rounded()) & ~1)
        return (width, height)
    }

    private static func label(width: Int, height: Int) -> String {
        let tier: String?
        switch max(width, height) {
        case 1280: tier = "720p"
        case 1920: tier = "1080p"
        case 2560: tier = "2K"
        case 3840: tier = "4K"
        default: tier = min(width, height) == 720 ? "720p" : nil
        }
        if let tier {
            return "\(tier) · \(width)×\(height)"
        }
        return "\(width)×\(height)"
    }
}

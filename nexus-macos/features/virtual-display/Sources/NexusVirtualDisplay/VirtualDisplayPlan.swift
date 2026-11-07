import Foundation

/// The numbers behind a virtual monitor. No system calls, so the tests can check them.
public enum VirtualDisplayPlan {
    public static let maxWidth = 3840
    public static let maxHeight = 2160
    public static let rates = [60, 120]
    public static let defaultRate = 120

    /// The viewer's screen in pixels, scaled down to fit 4K and the encoder, in even numbers.
    public static func fit(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (1920, 1080) }
        let scale = min(1, Double(maxWidth) / Double(width), Double(maxHeight) / Double(height))
        let fitted = (
            width: max(640, Int((Double(width) * scale).rounded()) & ~1),
            height: max(480, Int((Double(height) * scale).rounded()) & ~1)
        )
        return fitted
    }

    /// Only 60 and 120 Hz are offered.
    public static func rate(_ requested: Int) -> Int {
        requested >= 120 ? 120 : 60
    }

    /// A mode for the full pixel size, and one half as large that macOS draws at 2x.
    public static func modes(width: Int, height: Int) -> [(width: Int, height: Int)] {
        let half = (width: (width / 2) & ~1, height: (height / 2) & ~1)
        guard half.width >= 640, half.height >= 360 else { return [(width, height)] }
        return [(width, height), half]
    }

    /// A screen at least 2880 pixels wide is a Retina-class screen. It starts at 2x so text is not tiny.
    public static func startsHiDPI(width: Int, height: Int) -> Bool {
        width >= 2880 && height >= 1620
    }

    /// The size in points macOS should start with.
    public static func startMode(width: Int, height: Int) -> (width: Int, height: Int) {
        startsHiDPI(width: width, height: height) ? modes(width: width, height: height).last! : (width, height)
    }

    /// A rough physical size, so macOS picks sensible scaling: 110 pixels per inch at 1x, 220 at 2x.
    public static func millimeters(width: Int, height: Int) -> (width: Double, height: Double) {
        let ppi = startsHiDPI(width: width, height: height) ? 220.0 : 110.0
        return (Double(width) / ppi * 25.4, Double(height) / ppi * 25.4)
    }

    /// The monitor really runs at the rate asked for. macOS reports 0 for some virtual modes, which counts as unknown.
    public static func rateMatches(reported: Double, wanted: Int) -> Bool {
        reported == 0 || abs(reported - Double(wanted)) < 1
    }
}

import Foundation

/// When the main window opens with the launch animation, and where that animation is at a given moment.
///
/// The animation plays once, the first time the window shows in a launch the user started by hand: the first
/// launch, and a launch after Nexus was quit. A login launch, a launch that only sends files, opening a Nexus that
/// already runs, and a window coming back from the Dock open straight onto the app.
public struct LaunchSplash: Sendable {
    /// The five steps of the animation, as in the concept: background, logo, light pulse, text, then the app.
    public enum Step: Int, CaseIterable, Sendable {
        case background, logo, pulse, text, app
    }

    /// When each step starts, in seconds from the start of the animation.
    public static let logoStart: TimeInterval = 0.2
    public static let pulseStart: TimeInterval = 0.5
    public static let textStart: TimeInterval = 0.7
    public static let appStart: TimeInterval = 0.9
    /// The progress bar is full here, and the animation fades into the app.
    public static let duration: TimeInterval = 1.0
    /// How long the animation takes to fade into the app.
    public static let fade: TimeInterval = 0.3
    /// A window that first shows later than this after launch opens a Nexus that already runs.
    public static let launchWindow: TimeInterval = 3

    public private(set) var used = false

    public init() {}

    /// Whether the window that shows now gets the animation, without using it up.
    public func due(secondsSinceLaunch: TimeInterval, loginLaunch: Bool, sendLaunch: Bool) -> Bool {
        !used && !loginLaunch && !sendLaunch && secondsSinceLaunch < Self.launchWindow
    }

    /// Whether the window that shows now gets the animation. Only the first window of a launch asks, so any later one gets no.
    public mutating func take(secondsSinceLaunch: TimeInterval, loginLaunch: Bool, sendLaunch: Bool) -> Bool {
        defer { used = true }
        return due(secondsSinceLaunch: secondsSinceLaunch, loginLaunch: loginLaunch, sendLaunch: sendLaunch)
    }

    public static func step(at time: TimeInterval) -> Step {
        if time < logoStart { return .background }
        if time < pulseStart { return .logo }
        if time < textStart { return .pulse }
        if time < appStart { return .text }
        return .app
    }

    /// How far `time` is through `from…to`, from 0 to 1, eased out so a step settles softly.
    public static func progress(_ time: TimeInterval, from: TimeInterval, to: TimeInterval) -> Double {
        guard to > from else { return time >= to ? 1 : 0 }
        let linear = min(max((time - from) / (to - from), 0), 1)
        return 1 - pow(1 - linear, 3)
    }
}

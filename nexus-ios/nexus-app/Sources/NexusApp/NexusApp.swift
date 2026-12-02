import SwiftUI
import UIKit

@main
struct NexusApp: App {
    @UIApplicationDelegateAdaptor(NexusAppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    init() {
        AppLaunch.markStarted()
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onOpenURL { url in
                    model.acceptShared(url)
                }
        }
    }
}

/// When this process started, and whether its first window gets the launch animation.
@MainActor
enum AppLaunch {
    private static var started = Date()
    private static var splash = LaunchSplash()

    static func markStarted() { started = Date() }

    /// True only for the first window of a launch by hand: iOS opens the window of a background launch later,
    /// when the user brings a Nexus that already runs to the screen.
    static func takeSplash() -> Bool {
        splash.take(secondsSinceLaunch: Date().timeIntervalSince(started), foreground: UIApplication.shared.applicationState != .background)
    }
}

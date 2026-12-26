import SwiftUI
import UIKit

@main
struct NexusApp: App {
    @UIApplicationDelegateAdaptor(NexusAppDelegate.self) private var delegate
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppLaunch.markStarted()
        LocalAlerts.shared.install()
        let model = AppModel()
        QuietMode.live = model.features.quiet
        _model = StateObject(wrappedValue: model)
        NexusAppDelegate.restoreBluetooth = { [weak model] in
            guard let model else { return }
            model.start()
            if UIApplication.shared.applicationState == .background { model.sceneChanged(to: .background) }
        }
    }

    var body: some Scene {
        WindowGroup(id: "workspace") {
            RootView(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            model.sceneChanged(to: phase)
            if phase == .active {
                Task {
                    await model.features.quiet.refreshFilter()
                    model.features.quiet.applyIfActive()
                }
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

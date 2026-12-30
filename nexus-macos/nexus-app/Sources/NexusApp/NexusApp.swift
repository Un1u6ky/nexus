import NexusCore
import AppKit
import CoreServices
import NexusFileTransfer
import NexusRemoteAudio
import NexusRemoteCamera
import NexusRemoteDesktop
import NexusVirtualDisplay
import SwiftUI
import SystemExtensions

@main
struct NexusMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel()
    private let desktop = DesktopController()
    private let virtualDisplay = VirtualDisplayController()

    var body: some Scene {
        WindowGroup("Nexus", id: "main") {
            ContentView(model: model, desktop: desktop, virtualDisplay: virtualDisplay)
                .frame(minWidth: MainWindow.minimumSize.width, minHeight: MainWindow.minimumSize.height)
                .background(WindowOpenBridge())
                .background(WindowCloseGuard())
        }
        .defaultSize(MainWindow.minimumSize)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            // Settings is a page of the main window, in the sidebar as on Windows and Linux; ⌘, opens it there.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { [model] in
                    model.selectArea(.settings)
                    MainWindow.show()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        Window("Nexus", id: "send") {
            SendOfferWindow(model: model)
        }
        .defaultSize(width: 680, height: 420)
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarMenu()
        } label: {
            Image(nsImage: MenuBarSymbol.image)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Watches the model, so devices found after the window opened show up in it.
private struct SendOfferWindow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SendOfferView(
            devices: model.devices,
            startupError: model.startupError,
            prepare: model.start,
            send: { id, urls in
                model.selectArea(.fileTransfer, fromDevice: id)
                model.send(urls: urls, to: id)
            }
        )
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchSettled = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            MainWindow.launchedAt = Date()
            SendBridge.shared.userHasMainWindow = { MainWindow.userRequested }
            SendBridge.shared.noteMainWindowRequested = { MainWindow.userRequested = true }
            SendBridge.shared.launchIsQuiet = { MainWindow.quietLaunch }
            DesktopWindow.showMain = { MainWindow.show() }
        }
        guard Self.openedAtLogin() else { return }
        MainActor.assumeIsolated {
            MainWindow.quietLaunch = true
        }
        NSApp.setActivationPolicy(.accessory)
        MainWindowHider.shared.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        enableFinderService()
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        registerFinderExtension()
        MicrophoneDriverCleanup.install()
        SystemMicrophone.claim()
        SystemCamera.prepare()
        CameraExtensionCenter.shared.activate()
        if Self.openedAtLogin() {
            MainActor.assumeIsolated {
                MainWindow.quietLaunch = true
                MainWindow.conceal()
            }
            NSApp.setActivationPolicy(.accessory)
            MainWindowHider.shared.start()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                self?.launchSettled = true
                if MainWindow.quietLaunch {
                    MainWindow.conceal()
                    return
                }
                if !SendBridge.shared.hideMain {
                    MainWindow.userRequested = true
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SystemMicrophone.release()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            if MainWindow.quietLaunch, !launchSettled {
                MainWindow.conceal()
                return false
            }
            if SendBridge.shared.suppressMain {
                SendBridge.shared.concealMainWindow()
                return false
            }
            // A send that launched Nexus is not a request for the main window.
            if !MainWindow.userRequested, !launchSettled {
                return false
            }
            MainWindow.show()
            return true
        }
    }

    /// Login items arrive with this Apple event. A click in Finder or the Dock does not.
    private static func openedAtLogin() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else {
            return false
        }
        if event.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil {
            return true
        }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    @objc func sendViaNexus(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var paths = urls.map(\.path)
        if paths.isEmpty, let names = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            paths = names
        }
        guard !paths.isEmpty else {
            error.pointee = String(localized: "Nexus could not read the selected files.") as NSString
            return
        }
        offerSend(paths)
    }

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: text) else { return }
        if ["tel", "sms"].contains(url.scheme?.lowercased() ?? "") {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { FeatureLinks.open(url) }
            }
            return
        }
        // Any web page or app can open a nexus-send link. Only Nexus's own Finder extension may fill the Send
        // window with paths; from anywhere else a link could put a private folder one click from a phone.
        guard SendOfferText.trustedSender(Self.senderPath(event), app: Bundle.main.bundlePath) else {
            NSLog("Nexus ignored a nexus-send link that did not come from its Finder extension")
            return
        }
        offerSend(SendOfferText.paths(from: url))
    }

    /// The executable of the process that sent this Apple event, or nil when the event does not say.
    private static func senderPath(_ event: NSAppleEventDescriptor) -> String? {
        guard let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private func offerSend(_ paths: [String]) {
        let deliver = {
            MainActor.assumeIsolated {
                SendBridge.shared.offer(paths)
            }
        }
        if Thread.isMainThread {
            deliver()
        } else {
            DispatchQueue.main.async(execute: deliver)
        }
    }

    private func enableFinderService() {
        let domain = "pbs" as CFString
        let key = "NSServicesStatus" as CFString
        var status = CFPreferencesCopyAppValue(key, domain) as? [String: Any] ?? [:]
        status["local.nexus.macos - Nexus - sendViaNexus"] = [
            "enabled_context_menu": true,
            "enabled_services_menu": true,
        ]
        CFPreferencesSetAppValue(key, status as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        let refresh = Process()
        refresh.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        refresh.arguments = ["-update"]
        try? refresh.run()
    }

    private func registerFinderExtension() {
        let plug = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/NexusFinderSync.appex")
        guard FileManager.default.fileExists(atPath: plug.path) else { return }
        DispatchQueue.global(qos: .utility).async {
            let add = Process()
            add.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            add.arguments = ["-a", plug.path]
            try? add.run()
            add.waitUntilExit()
            let enable = Process()
            enable.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            enable.arguments = ["-e", "use", "-i", "local.nexus.macos.findersync"]
            try? enable.run()
            enable.waitUntilExit()
        }
    }
}

/// Whether the main window is on screen. Closing the window only hides it, and a hidden SwiftUI window
/// still rebuilds and lays out every page on each model change, about once a second. While the window
/// is closed or in the Dock the pages are taken out of it, so Nexus in the menu bar does next to nothing.
@MainActor
final class MainWindowShown: ObservableObject {
    static let shared = MainWindowShown()
    @Published var shown = true

    func update(_ window: NSWindow) {
        let next = window.isVisible && !window.isMiniaturized
        if next != shown { shown = next }
    }
}

@MainActor
enum MainWindow {
    static var open: () -> Void = {}
    /// Set once the user has the main window, or a launch was not a file send.
    static var userRequested = false
    /// Login launch stays in the menu bar until the user asks for the window.
    static var quietLaunch = false
    /// The window opens at its smallest size on every launch and cannot be made smaller.
    static let minimumSize = CGSize(width: 1003, height: 653)
    static var launchedAt = Date()
    private static var splash = LaunchSplash()

    /// Whether the window showing now opens with the launch animation: the first window of a launch by hand.
    static var splashDue: Bool {
        splash.due(secondsSinceLaunch: Date().timeIntervalSince(launchedAt), loginLaunch: quietLaunch, sendLaunch: SendBridge.shared.hideMain)
    }

    /// Uses up the launch animation: true only for the first window of a launch by hand.
    static func takeSplash() -> Bool {
        splash.take(secondsSinceLaunch: Date().timeIntervalSince(launchedAt), loginLaunch: quietLaunch, sendLaunch: SendBridge.shared.hideMain)
    }

    static func show() {
        quietLaunch = false
        userRequested = true
        SendBridge.shared.hideMain = false
        SendBridge.shared.suppressMain = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Build the pages before the window reaches the screen, so it does not open blank.
        MainWindowShown.shared.shown = true
        if let window = NSApp.windows.first(where: isMainWindow) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        open()
    }

    static func conceal() {
        guard quietLaunch else { return }
        for window in NSApp.windows where isMainWindow(window) || window.title == "Nexus" && window.identifier?.rawValue != "send" {
            window.orderOut(nil)
        }
    }

    private static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == "main"
    }
}

private struct WindowCloseGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window, context.coordinator.window !== window else { return }
            window.identifier = NSUserInterfaceItemIdentifier("main")
            // Each launch opens the window at its smallest size, whatever size it was left at.
            MainActor.assumeIsolated {
                window.setContentSize(MainWindow.minimumSize)
                window.contentMinSize = MainWindow.minimumSize
            }
            window.center()
            context.coordinator.window = window
            context.coordinator.original = window.delegate
            window.delegate = context.coordinator
            context.coordinator.watch(window)
            MainActor.assumeIsolated {
                if SendBridge.shared.hideMain || MainWindow.quietLaunch {
                    window.orderOut(nil)
                    MainWindowShown.shared.update(window)
                }
            }
        }
    }

    func makeCoordinator() -> CloseCoordinator { CloseCoordinator() }

    final class CloseCoordinator: NSObject, NSWindowDelegate {
        weak var window: NSWindow?
        weak var original: NSWindowDelegate?
        private var observers: [NSObjectProtocol] = []

        /// Follows whether the window is on screen. Notifications, not delegate methods:
        /// the delegate methods would no longer reach SwiftUI's own delegate.
        func watch(_ window: NSWindow) {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    guard let window else { return }
                    MainActor.assumeIsolated { MainWindowShown.shared.update(window) }
                }
            }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            sender.orderOut(nil)
            MainActor.assumeIsolated { MainWindowShown.shared.update(sender) }
            let otherVisible = NSApp.windows.contains { window in
                window !== sender && window.isVisible && window.level == .normal
            }
            if !otherVisible {
                NSApp.setActivationPolicy(.accessory)
            }
            return false
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(windowShouldClose(_:)) { return true }
            if super.responds(to: aSelector) { return true }
            return original?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            original
        }
    }
}

private struct WindowOpenBridge: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                MainWindow.open = { openWindow(id: "main") }
                SendBridge.shared.open = { openWindow(id: "send") }
                if !SendBridge.shared.paths.isEmpty {
                    openWindow(id: "send")
                }
                if SendBridge.shared.hideMain || MainWindow.quietLaunch {
                    MainWindow.conceal()
                }
            }
    }
}

private enum MenuBarSymbol {
    static let image: NSImage = {
        let loaded = Bundle.main.image(forResource: "MenuBarIcon")
        let image = loaded ?? NSImage(
            systemSymbolName: "laptopcomputer.and.iphone",
            accessibilityDescription: "Nexus"
        ) ?? NSImage()
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }()
}

private struct MenuBarMenu: View {
    var body: some View {
        Button("Open Nexus") { MainWindow.show() }
        Divider()
        Button("Quit Nexus") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

private final class CameraExtensionCenter: NSObject, OSSystemExtensionRequestDelegate {
    static let shared = CameraExtensionCenter()

    func activate() {
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: "local.nexus.macos.camera", queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        NSLog("Nexus Camera is waiting for approval in System Settings.")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        NSLog("Nexus Camera extension installed.")
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        NSLog("Nexus Camera extension failed: \(error.localizedDescription)")
    }
}

/// tel: and sms: links. A link that arrives before Nexus has started waits for it.
@MainActor
enum FeatureLinks {
    static var handler: ((URL) -> Bool)? {
        didSet {
            let waiting = pending
            pending = []
            waiting.forEach { open($0) }
        }
    }
    private static var pending: [URL] = []

    static func open(_ url: URL) {
        guard let handler else {
            pending.append(url)
            return
        }
        _ = handler(url)
    }
}

import AppKit
import NexusRemoteDesktop
import SwiftUI

@main
struct NexusMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = AppModel()
    private let desktop = DesktopController()

    var body: some Scene {
        WindowGroup("Nexus", id: "main") {
            ContentView(model: model, desktop: desktop)
                .frame(minWidth: 820, minHeight: 520)
                .background(WindowOpenBridge())
                .background(WindowCloseGuard())
        }
        .defaultSize(width: 920, height: 600)

        MenuBarExtra {
            MenuBarMenu(model: model)
        } label: {
            Image(nsImage: MenuBarSymbol.image)
        }
        .menuBarExtraStyle(.menu)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindow.show()
        return true
    }
}

enum MainWindow {
    static var open: () -> Void = {}

    static func show() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: isMainWindow) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        open()
    }

    private static func isMainWindow(_ window: NSWindow) -> Bool {
        window.canBecomeMain && window.styleMask.contains(.titled)
    }
}

private struct WindowCloseGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window, context.coordinator.window !== window else { return }
            context.coordinator.window = window
            context.coordinator.original = window.delegate
            window.delegate = context.coordinator
        }
    }

    func makeCoordinator() -> CloseCoordinator { CloseCoordinator() }

    final class CloseCoordinator: NSObject, NSWindowDelegate {
        weak var window: NSWindow?
        weak var original: NSWindowDelegate?

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            sender.orderOut(nil)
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
    @ObservedObject var model: AppModel

    var body: some View {
        Button("Open Nexus") { MainWindow.show() }
        Divider()
        if model.devices.isEmpty {
            Text("No devices nearby")
        } else {
            ForEach(model.devices) { device in
                Button(device.deviceName) {
                    model.selectedID = device.id
                    model.section = .nearby
                    MainWindow.show()
                }
            }
        }
        Divider()
        Button("Quit Nexus") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

}

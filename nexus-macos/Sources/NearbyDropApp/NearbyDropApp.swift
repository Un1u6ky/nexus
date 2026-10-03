import AppKit
import SwiftUI

@main
struct NearbyDropMain: App {
    private let model = AppModel()

    var body: some Scene {
        WindowGroup("Nexus") {
            ContentView(model: model)
                .frame(minWidth: 820, minHeight: 520)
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
        Button("Open Nexus") { showMainWindow() }
        Divider()
        if model.devices.isEmpty {
            Text("No devices nearby")
        } else {
            ForEach(model.devices) { device in
                Button(device.deviceName) {
                    model.selectedID = device.id
                    model.section = .nearby
                    showMainWindow()
                }
            }
        }
        Divider()
        Button("Quit Nexus") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.canBecomeMain {
            window.makeKeyAndOrderFront(nil)
            return
        }
    }
}

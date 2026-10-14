import AppKit
import NexusRemoteDesktop
import SwiftUI

struct RemoteDesktopView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var desktop: DesktopController

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 300)
                .frame(maxHeight: .infinity, alignment: .top)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .task {
            desktop.onHostStopped = { DesktopWindow.presentHostStopped() }
            desktop.onViewerDismissed = { DesktopWindow.closeQuietly() }
            desktop.onConnected = { DesktopWindow.show(controller: desktop) }
            desktop.browse(selfID: model.localIdentity()?.id)
        }
        .sheet(item: $desktop.incoming, onDismiss: { desktop.incomingDismissed() }) { request in
            VStack(alignment: .leading, spacing: 16) {
                Text("\(request.name) wants to view this screen")
                    .font(.title2.bold())
                Text("Allow this only if you recognize the computer. It will see the main screen and control the pointer.")
                HStack {
                    Spacer()
                    Button("Reject", role: .cancel) { desktop.reject() }
                        .keyboardShortcut(.cancelAction)
                    Button("Allow") { desktop.allow() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 440)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Refresh") { desktop.refreshList() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            List(selection: $desktop.selectedPeer) {
                if desktop.peers.isEmpty {
                    ContentUnavailableView(
                        "No screens yet",
                        systemImage: "display",
                        description: Text("A Mac that is sharing its screen on this network shows up here.")
                    )
                } else {
                    ForEach(desktop.peers) { peer in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.name)
                            Text(peer.host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(peer.id)
                    }
                }
            }
            thisMac
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var thisMac: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(desktop.status)
                .font(.callout)
            Text("Frame rate")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Frame rate", selection: Binding(
                get: { desktop.framesPerSecond },
                set: { desktop.setFrameRate($0) }
            )) {
                Text("60 fps").tag(60)
                Text("120 fps").tag(120)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if desktop.sharing {
                Button("Stop sharing") { desktop.stopSharing() }
            } else {
                Button("Share screen") {
                    guard let identity = model.localIdentity() else { return }
                    desktop.share(id: identity.id, name: identity.name)
                }
            }
            Button("Show this screen") {
                DesktopWindow.show(controller: desktop, title: "This screen")
                desktop.preview(excluding: DesktopWindow.screenWindowID)
            }
        }
        .padding(12)
    }

    private var detail: some View {
        Group {
            if let peer = desktop.peers.first(where: { $0.id == desktop.selectedPeer }) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(peer.name)
                        .font(.largeTitle.bold())
                    Text("On the local network · \(peer.host)")
                        .foregroundStyle(.secondary)
                    Button("View desktop") {
                        desktop.view(peer)
                    }
                    .keyboardShortcut(.defaultAction)
                    Spacer()
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ContentUnavailableView("Remote desktop", systemImage: "display", description: Text("Select a Mac that is sharing its screen."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

final class DesktopWindow: NSObject, NSWindowDelegate {
    static let shared = DesktopWindow()
    private var window: NSWindow?
    private weak var controller: DesktopController?

    static var screenWindowID: UInt32? {
        guard let number = shared.window?.windowNumber, number > 0 else { return nil }
        return UInt32(number)
    }

    static func show(controller: DesktopController, title: String = "Remote desktop") {
        shared.open(controller, title: title)
    }

    private func open(_ controller: DesktopController, title: String) {
        self.controller = controller
        if let existing = window {
            existing.delegate = nil
            window = nil
            existing.close()
        }
        let host = NSHostingView(rootView: DesktopScreen(controller: controller))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    static func closeQuietly() {
        DispatchQueue.main.async {
            let window = shared.window
            shared.window = nil
            window?.delegate = nil
            window?.close()
        }
    }

    static func presentHostStopped() {
        DispatchQueue.main.async {
            let window = shared.window
            shared.window = nil
            window?.delegate = nil
            window?.close()
            MainActor.assumeIsolated {
                MainWindow.show()
            }
            let alert = NSAlert()
            alert.messageText = "The other computer stopped sharing."
            alert.informativeText = "The remote desktop closed."
            if let host = NSApp.mainWindow, host !== window {
                alert.beginSheetModal(for: host)
            } else {
                alert.runModal()
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        controller?.closeView()
        window = nil
    }
}

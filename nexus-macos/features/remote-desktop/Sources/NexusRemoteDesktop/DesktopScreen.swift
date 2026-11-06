import AppKit
import SwiftUI

public struct RemoteDesktopView: View {
    @ObservedObject var desktop: DesktopController
    var identity: () -> (id: UUID, name: String)?

    public init(desktop: DesktopController, identity: @escaping () -> (id: UUID, name: String)?) {
        self.desktop = desktop
        self.identity = identity
    }

    public var body: some View {
        detail
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button("Refresh", systemImage: "arrow.clockwise") { desktop.refreshList() }
                    .help("Look for shared screens again")
            }
        }
        .task {
            desktop.onHostStopped = { DesktopWindow.presentHostStopped() }
            desktop.onViewerDismissed = { DesktopWindow.closeQuietly() }
            desktop.onConnected = { DesktopWindow.show(controller: desktop) }
            desktop.browse(selfID: identity()?.id)
        }
        .onAppear { desktop.refreshDisplays() }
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

    private var detail: some View {
        Form {
            Section {
                if desktop.peers.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "display")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .symbolEffect(.pulse)
                        Text("Looking for computers that share their screen on this network…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(desktop.peers) { peer in
                        HStack(spacing: 12) {
                            Image(systemName: "display")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name)
                                    .fontWeight(.medium)
                                Text("On the local network · \(peer.host)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("View", systemImage: "play.fill") { desktop.view(peer) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            } header: {
                Text("View another computer")
            }

            Section {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(desktop.sharing ? Color.green : Color.secondary.opacity(0.6))
                            .frame(width: 8, height: 8)
                        Text(desktop.status)
                    }
                }
                Picker("Frame rate", selection: Binding(
                    get: { desktop.framesPerSecond },
                    set: { desktop.setFrameRate($0) }
                )) {
                    Text("60 fps").tag(60)
                    Text("120 fps").tag(120)
                }
                .pickerStyle(.segmented)
                if !desktop.displays.isEmpty {
                    Picker("Monitor", selection: Binding(
                        get: { desktop.displayID },
                        set: { desktop.setDisplay($0) }
                    )) {
                        ForEach(desktop.displays) { display in
                            Text(display.name).tag(display.id)
                        }
                    }
                }
                if !desktop.resolutions.isEmpty {
                    Picker("Resolution", selection: Binding(
                        get: { desktop.resolutionID },
                        set: { desktop.setResolution($0) }
                    )) {
                        ForEach(desktop.resolutions) { size in
                            Text(size.label).tag(size.id)
                        }
                    }
                }
                HStack {
                    Button("Preview This Screen") {
                        DesktopWindow.show(controller: desktop, title: "This screen")
                        desktop.preview(excluding: DesktopWindow.screenWindowID)
                    }
                    Spacer()
                    if desktop.sharing {
                        Button("Stop Sharing", role: .destructive) { desktop.stopSharing() }
                    } else {
                        Button("Share Screen") {
                            guard let identity = identity() else { return }
                            desktop.share(id: identity.id, name: identity.name)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } header: {
                Text("Share this Mac")
            } footer: {
                Text("A confirmed computer can view this screen and control the pointer.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DesktopPlayback: View {
    @ObservedObject var controller: DesktopController

    var body: some View {
        DesktopScreen(controller: controller)
    }
}

public final class DesktopWindow: NSObject, NSWindowDelegate {
    public static let shared = DesktopWindow()
    public static var showMain: () -> Void = {}
    private var window: NSWindow?
    private var baseTitle = "Remote desktop"
    private weak var controller: DesktopController?

    public static var screenWindowID: UInt32? {
        guard let number = shared.window?.windowNumber, number > 0 else { return nil }
        return UInt32(number)
    }

    public static func show(controller: DesktopController, title: String = "Remote desktop") {
        shared.open(controller, title: title)
    }

    public static func showFrameRate(_ fps: Int) {
        guard let window = shared.window else { return }
        window.title = "\(shared.baseTitle) · \(fps) fps"
    }

    private func open(_ controller: DesktopController, title: String) {
        self.controller = controller
        baseTitle = title
        if let existing = window {
            existing.delegate = nil
            window = nil
            existing.close()
        }
        let host = NSHostingView(rootView: DesktopPlayback(controller: controller))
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

    public static func closeQuietly() {
        DispatchQueue.main.async {
            let window = shared.window
            shared.window = nil
            window?.delegate = nil
            window?.close()
        }
    }

    public static func presentHostStopped() {
        DispatchQueue.main.async {
            let window = shared.window
            shared.window = nil
            window?.delegate = nil
            window?.close()
            MainActor.assumeIsolated {
                showMain()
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

    public func windowWillClose(_ notification: Notification) {
        controller?.closeView()
        window = nil
    }
}

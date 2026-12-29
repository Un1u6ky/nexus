import AppKit
import SwiftUI

public struct RemoteDesktopView: View {
    @ObservedObject var desktop: DesktopController
    var identity: () -> (id: UUID, name: String)?
    /// The computer chosen in the toolbar: only it is listed. Nil lists every computer found.
    var only: (id: UUID, name: String)?
    /// An optional section built by the window, such as Nexus Direct buttons for nearby computers.
    var directSection: AnyView?

    public init(desktop: DesktopController, identity: @escaping () -> (id: UUID, name: String)?, only: (id: UUID, name: String)? = nil, directSection: AnyView? = nil) {
        self.desktop = desktop
        self.identity = identity
        self.only = only
        self.directSection = directSection
    }

    private var shown: [DesktopPeer] {
        guard let only else { return desktop.peers }
        return desktop.peers.filter { $0.id == only.id }
    }

    public var body: some View {
        detail
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            if let directSection {
                directSection
            }
            Section {
                if shown.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "display")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .modifier(WaitingPulse())
                        Text(only.map { String(localized: "Waiting for \($0.name) to share its screen…") } ?? String(localized: "Looking for computers that share their screen on this network…"))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(shown) { peer in
                        HStack(spacing: 12) {
                            Image(systemName: "display")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name)
                                    .fontWeight(.medium)
                                Text("On the local network")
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
                    .multilineTextAlignment(.leading)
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

/// Control-Option-Shift-D leaves a full-screen picture.
public enum DesktopExitKey {
    /// The physical D key, so the chord works on any keyboard layout (on Russian it types "в").
    public static let keyCode: UInt16 = 0x02

    public static func matches(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let held = flags.intersection([.control, .option, .shift, .command])
        return keyCode == Self.keyCode && held == [.control, .option, .shift]
    }
}

public final class DesktopWindow: NSObject, NSWindowDelegate {
    public static let shared = DesktopWindow()
    public static var showMain: () -> Void = {}
    private var window: NSWindow?
    private var baseTitle = String(localized: "Remote desktop")
    private weak var controller: DesktopController?
    private var fullScreen = false
    private var exitMonitor: Any?

    /// True while a virtual display fills a screen here. The picture draws the other computer's pointer, so the
    /// view hides this Mac's own over it; the window of a remote desktop keeps it.
    public static var showsDisplay: Bool { shared.fullScreen }

    public static func show(controller: DesktopController) {
        shared.open(controller, title: String(localized: "Remote desktop"), fullScreen: false)
    }

    /// Opens the picture full screen on `screen`, like a monitor plugged into this Mac.
    /// Control-Option-Shift-D closes it. That key is not sent to the other computer.
    public static func showFullScreen(controller: DesktopController, title: String, on screen: NSScreen?) {
        shared.open(controller, title: title, fullScreen: true, screen: screen)
    }

    /// The Mac screen the picture would fill and its size in pixels.
    public static func pixelSize(of screen: NSScreen?) -> (width: Int, height: Int)? {
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        if let mode = CGDisplayCopyDisplayMode(id), mode.pixelWidth > 0, mode.pixelHeight > 0 {
            return (mode.pixelWidth, mode.pixelHeight)
        }
        let scale = screen.backingScaleFactor
        return (Int(screen.frame.width * scale), Int(screen.frame.height * scale))
    }

    public static func showFrameRate(_ fps: Int) {
        guard let window = shared.window else { return }
        window.title = "\(shared.baseTitle) · \(fps) fps"
    }

    private func open(_ controller: DesktopController, title: String, fullScreen: Bool, screen: NSScreen? = nil) {
        self.controller = controller
        baseTitle = title
        removeExitMonitor()
        self.fullScreen = fullScreen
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
        if fullScreen {
            window.collectionBehavior.insert(.fullScreenPrimary)
            if let screen {
                window.setFrame(screen.visibleFrame, display: false)
            }
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        if fullScreen {
            window.toggleFullScreen(nil)
            exitMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard DesktopExitKey.matches(keyCode: event.keyCode, flags: event.modifierFlags),
                      let window = self?.window, event.window === window else { return event }
                // Control, Option and Shift already went to the other computer. Let them go there before closing.
                for code: UInt16 in [0x3B, 0x3A, 0x38] {
                    self?.controller?.key(code, down: false)
                }
                window.close()
                return nil
            }
        }
    }

    private func removeExitMonitor() {
        if let exitMonitor {
            NSEvent.removeMonitor(exitMonitor)
        }
        exitMonitor = nil
    }

    public func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        // A display has no menu bar or Dock sliding in at the edges.
        fullScreen ? [.fullScreen, .hideDock, .hideMenuBar] : proposedOptions
    }

    public static func closeQuietly() {
        DispatchQueue.main.async {
            let window = shared.window
            shared.window = nil
            shared.fullScreen = false
            shared.removeExitMonitor()
            window?.delegate = nil
            window?.close()
        }
    }

    public static func presentHostStopped() {
        DispatchQueue.main.async {
            let window = shared.window
            shared.window = nil
            shared.fullScreen = false
            shared.removeExitMonitor()
            window?.delegate = nil
            window?.close()
            MainActor.assumeIsolated {
                showMain()
            }
            let alert = NSAlert()
            alert.messageText = String(localized: "The other computer stopped sharing.")
            alert.informativeText = String(localized: "The remote desktop closed.")
            if let host = NSApp.mainWindow, host !== window {
                alert.beginSheetModal(for: host)
            } else {
                alert.runModal()
            }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        removeExitMonitor()
        fullScreen = false
        controller?.closeView()
        window = nil
    }
}

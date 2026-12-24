import AppKit
import NexusCore
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class SendBridge: ObservableObject {
    public static let shared = SendBridge()

    @Published public var paths: [String] = []
    @Published public var status = ""
    public var open: () -> Void = {}
    public var hideMain = false
    /// True only while a send is opening, so a reopen event does not surface the main window.
    public var suppressMain = false
    public var userHasMainWindow: () -> Bool = { false }
    public var noteMainWindowRequested: () -> Void = {}
    public var launchIsQuiet: () -> Bool = { false }

    public func offer(_ paths: [String]) {
        let files = paths.filter { !$0.isEmpty }
        guard !files.isEmpty else { return }
        let mainVisible = NSApp.windows.contains { Self.isMainWindow($0) && $0.isVisible }
        let keepMain = SendOfferText.keepMain(userRequested: userHasMainWindow(), mainVisible: mainVisible)
        hideMain = !keepMain
        suppressMain = !keepMain
        self.paths = files
        status = ""
        NSApp.activate(ignoringOtherApps: true)
        open()
        guard hideMain else { return }
        MainWindowHider.shared.start()
        concealMainWindow()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.concealMainWindow()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                self?.suppressMain = false
                self?.noteMainWindowRequested()
            }
        }
    }

    public func concealMainWindow() {
        guard hideMain else { return }
        for window in NSApp.windows where window.identifier?.rawValue == "main" {
            window.orderOut(nil)
        }
        NSApp.windows.first { $0.identifier?.rawValue == "send" }?.makeKeyAndOrderFront(nil)
    }

    public static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == "main" && window.isVisible
    }
}

public final class MainWindowHider: NSObject {
    public static let shared = MainWindowHider()
    private var started = false

    public func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func hide() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard SendBridge.shared.hideMain || SendBridge.shared.launchIsQuiet() else { return }
                for window in NSApp.windows where window.identifier?.rawValue == "main" && window.isVisible {
                    window.orderOut(nil)
                }
            }
        }
    }
}

public struct SendOfferView: View {
    var devices: [NearbyDevice]
    var startupError: String?
    var prepare: () -> Void
    var send: (UUID, [URL]) -> Void
    @ObservedObject private var bridge = SendBridge.shared
    /// A small picture of the one file being sent, as Finder shows it. Nil until it is made, or when there is none.
    @State private var preview: NSImage?

    public init(devices: [NearbyDevice], startupError: String?, prepare: @escaping () -> Void, send: @escaping (UUID, [URL]) -> Void) {
        self.devices = devices
        self.startupError = startupError
        self.prepare = prepare
        self.send = send
    }

    private var targets: [NearbyDevice] {
        devices
            .filter(\.canSendFiles)
            .sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 24) {
            fileColumn
                .frame(width: 220)
            VStack(alignment: .leading, spacing: 8) {
                Text("Devices:")
                    .font(.title3)
                ZStack {
                    if targets.isEmpty {
                        Text(startupError ?? String(localized: "Looking for devices…"))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(targets) { device in
                            Button {
                                choose(device)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.deviceName)
                                        .foregroundStyle(.primary)
                                    let platform = device.isIPad ? "iPadOS" : device.platform.label
                                    Text(device.trust == .trusted ? "\(platform) · \(String(localized: "Trusted"))" : platform)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .listStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !bridge.status.isEmpty {
                    Text(bridge.status)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(20)
        .frame(width: 680, height: 420)
        .background(SendWindowPlacement())
        .onAppear { prepare() }
    }

    private var fileColumn: some View {
        VStack(spacing: 12) {
            Image(nsImage: preview ?? icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 96, height: 96)
                .task(id: bridge.paths) {
                    preview = nil
                    preview = await SendPreview.thumbnail(of: bridge.paths)
                }
            Text(SendOfferText.title(paths: bridge.paths))
                .font(.title3)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .truncationMode(.middle)
            Text(subtitle)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
        .frame(maxHeight: .infinity)
    }

    private var subtitle: String {
        if bridge.paths.count == 1 {
            return describe(bridge.paths[0])
        }
        return bridge.paths.prefix(3).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
    }

    private var icon: NSImage {
        if bridge.paths.count == 1 {
            return NSWorkspace.shared.icon(forFile: bridge.paths[0])
        }
        return NSWorkspace.shared.icon(for: .folder)
    }

    private func choose(_ device: NearbyDevice) {
        guard startupError == nil else {
            bridge.status = startupError ?? String(localized: "Nexus is still starting.")
            return
        }
        let urls = bridge.paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        bridge.status = String(localized: "Sending to \(device.deviceName).")
        send(device.deviceId, urls)
        SendWindowPlacement.close()
    }

    private func describe(_ path: String) -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return "" }
        if isDirectory.boolValue { return String(localized: "Folder") }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        return SendOfferText.sizeLabel(bytes)
    }
}

/// The picture of the file in the send window: its contents for a photo, a PDF, or a document, drawn by Quick Look.
public enum SendPreview {
    /// One file gets its preview. Several files and a folder keep the icon.
    public static func target(_ paths: [String]) -> URL? {
        guard paths.count == 1, let path = paths.first else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func thumbnail(of paths: [String]) async -> NSImage? {
        guard let url = target(paths) else { return nil }
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2 }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96), scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

private struct SendWindowPlacement: NSViewRepresentable {
    func makeNSView(context: Context) -> PlacementView { PlacementView() }
    func updateNSView(_ nsView: PlacementView, context: Context) {}

    static func close() {
        NSApp.windows.first { $0.identifier?.rawValue == "send" }?.close()
    }
}

private final class PlacementView: NSView {
    private var placed = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !placed else { return }
        placed = true
        window.identifier = NSUserInterfaceItemIdentifier("send")
        window.title = "Nexus"
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: mouse.x, y: mouse.y, width: 680, height: 420)
        let width: CGFloat = 680
        let height: CGFloat = 420
        var origin = NSPoint(x: mouse.x - width / 2, y: mouse.y - height + 48)
        origin.x = min(Swift.max(origin.x, visible.minX), Swift.max(visible.minX, visible.maxX - width))
        origin.y = min(Swift.max(origin.y, visible.minY), Swift.max(visible.minY, visible.maxY - height))
        window.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        window.makeKeyAndOrderFront(nil)
    }
}

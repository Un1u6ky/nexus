import AppKit
import NexusCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class SendBridge: ObservableObject {
    static let shared = SendBridge()

    @Published var paths: [String] = []
    @Published var status = ""
    var open: () -> Void = {}
    var hideMain = false
    /// True only while a send is opening, so a reopen event does not surface the main window.
    var suppressMain = false

    func offer(_ paths: [String]) {
        let files = paths.filter { !$0.isEmpty }
        guard !files.isEmpty else { return }
        let mainVisible = NSApp.windows.contains { Self.isMainWindow($0) && $0.isVisible }
        // A window that appeared only because this send launched Nexus is not one the user opened.
        let keepMain = MainWindow.userRequested && mainVisible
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
                MainWindow.userRequested = true
            }
        }
    }

    func concealMainWindow() {
        guard hideMain else { return }
        for window in NSApp.windows where window.identifier?.rawValue == "main" {
            window.orderOut(nil)
        }
        NSApp.windows.first { $0.identifier?.rawValue == "send" }?.makeKeyAndOrderFront(nil)
    }

    static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == "main" && window.isVisible
    }

}

private final class MainWindowHider: NSObject {
    static let shared = MainWindowHider()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func hide() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard SendBridge.shared.hideMain else { return }
                for window in NSApp.windows where window.identifier?.rawValue == "main" && window.isVisible {
                    window.orderOut(nil)
                }
            }
        }
    }
}

func sendPaths(from url: URL) -> [String] {
    guard url.scheme == "nexus-send" else { return [] }
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return items.filter { $0.name == "path" }.compactMap(\.value)
}

struct SendOfferView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var bridge = SendBridge.shared

    private var devices: [NearbyDevice] {
        model.devices
            .filter(\.canSendFiles)
            .sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            fileColumn
                .frame(width: 220)
            VStack(alignment: .leading, spacing: 8) {
                Text("Devices:")
                    .font(.title3)
                ZStack {
                    if devices.isEmpty {
                        Text(model.startupError ?? "Looking for devices…")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(devices) { device in
                            Button {
                                choose(device)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.deviceName)
                                        .foregroundStyle(.primary)
                                    Text(detail(device))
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
        .onAppear { model.start() }
    }

    private var fileColumn: some View {
        VStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
            Text(title)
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

    private var title: String {
        if bridge.paths.count == 1 {
            return URL(fileURLWithPath: bridge.paths[0]).lastPathComponent
        }
        if bridge.paths.isEmpty {
            return ""
        }
        return "\(bridge.paths.count) items"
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

    private func detail(_ device: NearbyDevice) -> String {
        let platform: String
        switch device.platform {
        case .macos: platform = "Mac"
        case .windows: platform = "Windows"
        case .ios: platform = "iPhone"
        case .android: platform = "Android"
        case .linux: platform = "Linux"
        }
        if device.trust == .trusted {
            return "\(platform) · Trusted"
        }
        return platform
    }

    private func choose(_ device: NearbyDevice) {
        guard model.startupError == nil else {
            bridge.status = model.startupError ?? "Nexus is still starting."
            return
        }
        let urls = bridge.paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        bridge.status = "Sending to \(device.deviceName)."
        model.selectedID = device.deviceId
        model.section = .nearby
        model.area = .fileTransfer
        model.send(urls: urls)
        SendWindowPlacement.close()
    }

    private func describe(_ path: String) -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return "" }
        if isDirectory.boolValue {
            return "Folder"
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        return formatBytes(bytes)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes < 1_000 {
            return "\(bytes) B"
        }
        if bytes < 1_000_000 {
            return String(format: "%.1f KB", locale: Locale.current, value / 1_000)
        }
        if bytes < 1_000_000_000 {
            return String(format: "%.1f MB", locale: Locale.current, value / 1_000_000)
        }
        return String(format: "%.2f GB", locale: Locale.current, value / 1_000_000_000)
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
        origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - width))
        origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - height))
        window.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        window.makeKeyAndOrderFront(nil)
    }
}

import AppKit
import FinderSync

/// Right-click item in Finder. The main app shows the send window.
@objc(NexusFinderSync)
final class NexusFinderSync: FIFinderSync {
    override init() {
        super.init()
        var folders: Set<URL> = [URL(fileURLWithPath: "/", isDirectory: true)]
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        folders.insert(home)
        for volume in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] {
            folders.insert(volume)
        }
        FIFinderSyncController.default().directoryURLs = folders
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        let menu = NSMenu(title: "")
        let item = NSMenuItem(title: "Nexus", action: #selector(sendToNexus(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "laptopcomputer.and.iphone", accessibilityDescription: "Nexus")
        menu.addItem(item)
        return menu
    }

    @objc private func sendToNexus(_ sender: Any?) {
        let paths = (FIFinderSyncController.default().selectedItemURLs() ?? []).map(\.path).filter { !$0.isEmpty }
        guard !paths.isEmpty else { return }
        var components = URLComponents()
        components.scheme = "nexus-send"
        components.host = "send"
        components.queryItems = paths.prefix(50).map { URLQueryItem(name: "path", value: $0) }
        guard let url = components.url else { return }
        NSWorkspace.shared.open(url)
    }
}

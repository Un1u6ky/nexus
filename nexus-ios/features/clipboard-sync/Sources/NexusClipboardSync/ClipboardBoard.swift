import UIKit

public enum ClipboardPayload: Equatable {
    case text(String)
    case image(Data)
}

public enum PasteboardAccess {
    static let concealed = "org.nspasteboard.ConcealedType"
    static let transient = "org.nspasteboard.TransientType"

    static func isPrivate(_ types: [String]) -> Bool {
        types.contains(concealed) || types.contains(transient)
    }

    /// iPadOS removes expired items even when Nexus is suspended. No reading of another app's clipboard is needed.
    @MainActor
    static func copyCode(_ code: String, to board: UIPasteboard = .general) {
        board.setItems([["public.utf8-plain-text": code, concealed: Data(), transient: Data()]],
                       options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
    }

    public static func paste() -> ClipboardPayload? {
        let board = UIPasteboard.general
        guard !isPrivate(board.types) else { return nil }
        if let image = board.image, let png = image.pngData(), !png.isEmpty {
            return .image(png)
        }
        if let text = board.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return .text(text)
        }
        return nil
    }

    public static func writeText(_ text: String) {
        UIPasteboard.general.string = text
    }

    public static func writeImage(_ data: Data) {
        guard let image = UIImage(data: data) else { return }
        UIPasteboard.general.image = image
    }

    public static func explanation(enabled: Bool, peerNames: [String]) -> String {
        if !enabled {
            return UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "Clipboard sync is off. Copies stay on this iPad.") : String(localized: "Clipboard sync is off. Copies stay on this iPhone.")
        }
        if peerNames.isEmpty {
            return String(localized: "Confirm a device on the Confirm devices page. Paste then sends the current text or photo.")
        }
        if peerNames.count == 1, let name = peerNames.first {
            return String(localized: "Paste sends the current text or photo to \(name). Nexus does not watch the clipboard while this app is in the background.")
        }
        return String(localized: "Paste sends the current text or photo to every trusted computer. Nexus does not watch the clipboard while this app is in the background.")
    }

    public static func thumbnail(_ data: Data) -> UIImage? {
        guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
        let scale = min(280 / source.size.width, 120 / source.size.height, 1)
        let target = CGSize(width: max(1, floor(source.size.width * scale)), height: max(1, floor(source.size.height * scale)))
        let renderer = UIGraphicsImageRenderer(size: target)
        return renderer.image { _ in
            source.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

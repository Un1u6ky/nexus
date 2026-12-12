import AppKit
import Foundation

public enum ClipboardPayload: Equatable {
    case text(String)
    case image(Data)
}

public protocol ClipboardSurface: AnyObject {
    var changeCount: Int { get }
    func readText() -> String?
    func writeText(_ text: String)
    func readImage() -> Data?
    func writeImage(_ data: Data)
    /// True while the pasteboard holds copied files. They are not sent as a photo or as text.
    var holdsFiles: Bool { get }
    /// True while the pasteboard holds private content: a one-time code from Nexus, or a password from a
    /// password manager. It is not sent to other devices and not kept in the history.
    var holdsPrivate: Bool { get }
}

public extension ClipboardSurface {
    var holdsFiles: Bool { false }
    var holdsPrivate: Bool { false }
}

public final class SystemClipboard: ClipboardSurface {
    public init() {}

    public var changeCount: Int { NSPasteboard.general.changeCount }

    public func readText() -> String? {
        NSPasteboard.general.string(forType: .string)
    }

    public func writeText(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// The files on the pasteboard, as Finder puts them there with Command+C.
    private var files: [URL] {
        (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    public var holdsFiles: Bool { !files.isEmpty }

    /// The markers of nspasteboard.org that clipboard managers and password managers follow.
    public static let privateTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
    ]

    public var holdsPrivate: Bool {
        !(NSPasteboard.general.types ?? []).filter(Self.privateTypes.contains).isEmpty
    }

    public func readImage() -> Data? {
        let board = NSPasteboard.general
        // Finder puts the file's icon next to a copied file. That icon is not a photo: with files on the
        // pasteboard only one picture file is read, from the file itself.
        let files = files
        if !files.isEmpty {
            guard ClipboardCopy.photoFile(files.map(\.path)) != nil,
                  let image = NSImage(contentsOf: files[0]),
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]),
                  !png.isEmpty
            else {
                return nil
            }
            return png
        }
        if let png = board.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = board.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           !png.isEmpty {
            return png
        }
        return nil
    }

    public func writeImage(_ data: Data) {
        let board = NSPasteboard.general
        if let rep = NSBitmapImageRep(data: data), let tiff = rep.tiffRepresentation {
            board.declareTypes([.png, .tiff], owner: nil)
            board.setData(data, forType: .png)
            board.setData(tiff, forType: .tiff)
        } else {
            board.declareTypes([.png], owner: nil)
            board.setData(data, forType: .png)
        }
    }
}

/// Decides which pasteboard text is local and which was just written from the network.
public struct ClipboardWatch: Equatable {
    public var lastText = ""
    public private(set) var suppress: String?
    public var watching = false

    public init() {}

    @discardableResult
    public mutating func receive(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        suppress = text
        lastText = text
        return true
    }

    /// The pasteboard generation of a network write was already skipped, so a later copy of the same text can be sent.
    public mutating func acknowledgeWrite() {
        suppress = nil
    }

    /// A local pasteboard change. The text just written from the network is consumed once and not sent back.
    public mutating func observe(_ text: String?) -> String? {
        guard watching else { return nil }
        guard let text, !text.isEmpty else { return nil }
        if let suppress, text == suppress {
            self.suppress = nil
            return nil
        }
        lastText = text
        return text
    }
}

/// Watches the system pasteboard and writes text back into it.
/// Command+C already fills the pasteboard; this only notices that change.
public final class ClipboardBoard {
    public var onLocalCopy: ((ClipboardPayload) -> Void)?
    public var lastText: String { watch.lastText }

    private let surface: any ClipboardSurface
    private let pollsAutomatically: Bool
    private var watch = ClipboardWatch()
    private var timer: Timer?
    private var changeCount: Int

    public init(surface: any ClipboardSurface = SystemClipboard(), pollsAutomatically: Bool = true) {
        self.surface = surface
        self.pollsAutomatically = pollsAutomatically
        changeCount = surface.changeCount
    }

    public func setWatching(_ on: Bool) {
        let wasWatching = watch.watching
        watch.watching = on
        if on, !wasWatching {
            changeCount = surface.changeCount
        }
        guard on, pollsAutomatically, timer == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func receive(_ text: String) {
        guard watch.receive(text) else { return }
        surface.writeText(text)
        changeCount = surface.changeCount
        watch.acknowledgeWrite()
    }

    public func receiveImage(_ data: Data) {
        guard !data.isEmpty else { return }
        surface.writeImage(data)
        changeCount = surface.changeCount
    }

    public func poll() {
        let count = surface.changeCount
        guard count != changeCount else { return }
        changeCount = count
        guard watch.watching else { return }
        if surface.holdsPrivate { return }
        if let image = surface.readImage(), !image.isEmpty {
            onLocalCopy?(.image(image))
            return
        }
        // A copied file that is not a picture stays here: files go through File transfer.
        if surface.holdsFiles { return }
        if let text = watch.observe(surface.readText()) {
            onLocalCopy?(.text(text))
        }
    }
}

public struct ClipboardHistoryItem: Identifiable {
    public let id: UUID
    public let text: String?
    public let image: Data?
    public let thumbnail: NSImage?

    public let source: String?
    public let time: Date?

    public init(id: UUID, text: String?, image: Data?, thumbnail: NSImage?, source: String? = nil, time: Date? = nil) {
        self.id = id
        self.text = text
        self.image = image
        self.thumbnail = thumbnail
        self.source = source
        self.time = time
    }
}

public enum ClipboardCopy {
    public static func explanation(enabled: Bool, peerNames: [String]) -> String {
        if !enabled {
            return String(localized: "Clipboard sync is off. Copies stay on this Mac.")
        }
        if peerNames.isEmpty {
            return String(localized: "Add a device on the Devices page. A copy on this Mac then goes to its clipboard.")
        }
        if peerNames.count == 1, let name = peerNames.first {
            return String(localized: "Copy text or a photo with Command+C. Paste on \(name) with its usual Paste. Recent copies stay here.")
        }
        return String(localized: "Copy text or a photo with Command+C. Paste on a trusted computer with its usual Paste. Recent copies stay here.")
    }

    /// The one copied file that is sent as a photo: a single picture file. Any other copied files are not a photo.
    public static func photoFile(_ paths: [String]) -> String? {
        guard paths.count == 1, let path = paths.first,
              ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "webp"].contains((path as NSString).pathExtension.lowercased())
        else { return nil }
        return path
    }

    public static func thumbnail(_ data: Data) -> NSImage? {
        guard let source = NSImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
        let scale = min(280 / source.size.width, 120 / source.size.height, 1)
        let target = NSSize(width: max(1, floor(source.size.width * scale)), height: max(1, floor(source.size.height * scale)))
        let thumb = NSImage(size: target)
        thumb.lockFocus()
        source.draw(in: NSRect(origin: .zero, size: target), from: NSRect(origin: .zero, size: source.size), operation: .copy, fraction: 1)
        thumb.unlockFocus()
        return thumb
    }
}

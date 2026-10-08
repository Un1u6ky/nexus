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

    public func readImage() -> Data? {
        let board = NSPasteboard.general
        if let png = board.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = board.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           !png.isEmpty {
            return png
        }
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              urls.count == 1,
              let url = urls.first,
              ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "webp"].contains(url.pathExtension.lowercased()),
              let image = NSImage(contentsOf: url),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]),
              !png.isEmpty
        else {
            return nil
        }
        return png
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
        if let image = surface.readImage(), !image.isEmpty {
            onLocalCopy?(.image(image))
            return
        }
        if let text = watch.observe(surface.readText()) {
            onLocalCopy?(.text(text))
        }
    }
}

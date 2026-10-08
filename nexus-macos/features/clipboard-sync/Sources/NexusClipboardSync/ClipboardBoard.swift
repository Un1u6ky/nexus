import AppKit
import Foundation

public protocol ClipboardSurface: AnyObject {
    var changeCount: Int { get }
    func readText() -> String?
    func writeText(_ text: String)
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
    public var onLocalCopy: ((String) -> Void)?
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

    public func poll() {
        let count = surface.changeCount
        guard count != changeCount else { return }
        changeCount = count
        if let text = watch.observe(surface.readText()) {
            onLocalCopy?(text)
        }
    }
}

import AppKit
import Foundation

/// Watches the system pasteboard and writes text back into it.
/// Command+C already fills the pasteboard; this only notices that change.
public final class ClipboardBoard {
    public var onLocalCopy: ((String) -> Void)?
    public private(set) var lastText = ""

    private var timer: Timer?
    private var changeCount = NSPasteboard.general.changeCount
    private var suppress: String?
    private var watching = false

    public init() {}

    public func setWatching(_ on: Bool) {
        watching = on
        if on {
            changeCount = NSPasteboard.general.changeCount
        }
        guard on, timer == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func receive(_ text: String) {
        guard !text.isEmpty else { return }
        suppress = text
        lastText = text
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        changeCount = board.changeCount
    }

    private func poll() {
        guard watching else { return }
        let board = NSPasteboard.general
        let count = board.changeCount
        guard count != changeCount else { return }
        changeCount = count
        guard let text = board.string(forType: .string), !text.isEmpty else { return }
        if let suppress, text == suppress {
            self.suppress = nil
            return
        }
        lastText = text
        onLocalCopy?(text)
    }
}

import AppKit

/// Puts a one-time code on the pasteboard as private content, with the markers of nspasteboard.org that
/// clipboard managers and password managers follow: clipboard history and Nexus clipboard sync leave it
/// out. A code copied on its own arrival is taken away after two minutes, and what was on the pasteboard
/// before comes back, unless something else was copied since.
@MainActor
public final class CodePasteboard {
    public static let shared = CodePasteboard()
    public nonisolated static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    public nonisolated static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    public nonisolated static let defaultKeep: TimeInterval = 120

    private let board: NSPasteboard
    private let keep: TimeInterval
    private var written = -1
    private var putBack = false
    private var saved: [[NSPasteboard.PasteboardType: Data]] = []
    private var pending: Task<Void, Never>?

    public init(board: NSPasteboard = .general, keep: TimeInterval = CodePasteboard.defaultKeep) {
        self.board = board
        self.keep = keep
    }

    /// True for pasteboard contents that are private: a code from Nexus, or a password from a password manager.
    public nonisolated static func isPrivate(_ types: [NSPasteboard.PasteboardType]?) -> Bool {
        guard let types else { return false }
        return types.contains(concealed) || types.contains(transient)
    }

    /// `putBackLater` is true for a code copied on its own, false for one the person copied.
    public func copy(_ code: String, putBackLater: Bool) {
        pending?.cancel()
        pending = nil
        // A code that follows one of ours still on the pasteboard keeps what was there before the first.
        let ours = putBack && board.changeCount == written
        if !ours {
            saved = snapshot()
        }
        board.clearContents()
        board.declareTypes([.string, Self.concealed, Self.transient], owner: nil)
        board.setString(code, forType: .string)
        board.setData(Data(), forType: Self.concealed)
        board.setData(Data(), forType: Self.transient)
        written = board.changeCount
        putBack = putBackLater
        guard putBackLater else {
            saved = []
            return
        }
        let delay = UInt64(keep * 1_000_000_000)
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.restore()
        }
    }

    private func snapshot() -> [[NSPasteboard.PasteboardType: Data]] {
        (board.pasteboardItems ?? []).map { item in
            var data: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let bytes = item.data(forType: type) { data[type] = bytes }
            }
            return data
        }
    }

    private func restore() {
        pending = nil
        let still = putBack && board.changeCount == written
        putBack = false
        let items = saved
        saved = []
        guard still else { return }
        board.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { data -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, bytes) in data { item.setData(bytes, forType: type) }
            return item
        }
        // What comes back was there already: it is not sent again and not added to the history.
        restored.first?.setData(Data(), forType: Self.transient)
        board.writeObjects(restored)
    }
}

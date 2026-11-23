import AppKit

/// Turns CoreGraphics screen points (origin top left of the main display) into AppKit points.
enum PointerFlip {
    static func cocoa(_ point: CGPoint) -> CGPoint {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: height - point.y)
    }

    static func cocoa(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A nearly clear window that refuses drops. Any drag that ends over it slides back.
final class PointerShield {
    private var window: NSPanel?

    func show(_ rect: CGRect) {
        let frame = PointerFlip.cocoa(rect)
        let window = self.window ?? Self.make()
        window.setFrame(frame, display: false)
        window.ignoresMouseEvents = false
        window.orderFrontRegardless()
        self.window = window
    }

    func hide() {
        window?.orderOut(nil)
    }

    static func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.hasShadow = false
        // Fully clear pixels let clicks and drops through, so keep one faint step of white.
        panel.backgroundColor = NSColor(white: 1, alpha: 0.01)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        return panel
    }
}

/// Starts a real AppKit drag with files that came from another computer, under the cursor that computer drives.
/// The shared pointer posts a mouse down into this window, the window begins the drag, and the posted
/// drags and mouse up that follow carry it to whatever app is under the cursor.
final class PointerDropSource: NSObject, NSDraggingSource {
    private var panel: NSPanel?
    private var urls: [URL] = []
    private var session: NSDraggingSession?
    /// A system drag with the files is under way.
    var dragging: Bool { session != nil }
    var onEnded: (() -> Void)?

    /// Puts the start window under point and calls ready once it can take the mouse down.
    func prepare(paths: [String], at point: CGPoint, ready: @escaping () -> Void) {
        urls = paths.map { URL(fileURLWithPath: $0) }
        let panel = self.panel ?? PointerShield.make()
        panel.level = .popUpMenu
        let view = StartView(owner: self)
        panel.contentView = view
        let size: CGFloat = 48
        panel.setFrame(PointerFlip.cocoa(CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)), display: true)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        self.panel = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: ready)
    }

    /// Covers the cursor so the coming mouse up lands here and the drag ends without a drop.
    func cancel(at point: CGPoint) {
        guard let panel else { return }
        let size: CGFloat = 96
        panel.contentView = NSView()
        panel.setFrame(PointerFlip.cocoa(CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)), display: true)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func close() {
        session = nil
        urls = []
        panel?.orderOut(nil)
    }

    fileprivate func begin(with event: NSEvent, in view: NSView) {
        guard session == nil, !urls.isEmpty else { return }
        let local = view.convert(event.locationInWindow, from: nil)
        let items: [NSDraggingItem] = urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            let offset = CGFloat(index) * 6
            item.setDraggingFrame(NSRect(x: local.x - 24 + offset, y: local.y - 24 - offset, width: 48, height: 48), contents: icon)
            return item
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
        self.session = session
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // The files are a stored copy. Moving them is still a copy for the target.
        context == .outsideApplication ? [.copy, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        // The start window must not be the drop target under the cursor.
        panel?.ignoresMouseEvents = true
        panel?.alphaValue = 0
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        close()
        onEnded?()
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    private final class StartView: NSView {
        weak var owner: PointerDropSource?

        init(owner: PointerDropSource) {
            self.owner = owner
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func mouseDown(with event: NSEvent) {
            owner?.begin(with: event, in: self)
        }

        override func mouseDragged(with event: NSEvent) {
            owner?.begin(with: event, in: self)
        }
    }
}

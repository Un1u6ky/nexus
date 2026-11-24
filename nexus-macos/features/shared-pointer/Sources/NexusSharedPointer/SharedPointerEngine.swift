import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

public struct PointerNeighbor: Identifiable, Equatable {
    public var id: UUID
    public var width: Int
    public var height: Int
    public var host: String

    public init(id: UUID, width: Int, height: Int, host: String) {
        self.id = id
        self.width = width
        self.height = height
        self.host = host
    }
}

public final class SharedPointerEngine {
    public var onNeighbors: (([PointerNeighbor]) -> Void)?
    public var onAnnounced: ((Set<UUID>) -> Void)?
    public var onAway: ((Bool) -> Void)?
    public var onAccessibility: ((Bool) -> Void)?
    public var onKey: ((UInt16, Bool, UInt8) -> Void)?
    /// The rotating id from the core, announced instead of the device id, and the way back from a heard id
    /// to a trusted device. Set both before enabling.
    public var presence: (() -> UUID?)?
    public var resolve: ((UUID) -> UUID)? {
        didSet {
            let resolve = resolve
            DispatchQueue.main.async { [weak self] in self?.browser.resolve = resolve }
        }
    }
    public var draggedPaths: () -> [String] = { [] }
    /// The drag pasteboard's change count. A file drag that started after the mouse down changes it.
    public var dragBoardCount: () -> Int = { 0 }
    public var onFiles: ((UUID, [String]) -> Void)?
    /// Dragged files arrived after the button came up on the other computer. The app keeps them in its save folder.
    public var onSaveDropped: (([String]) -> Void)?
    public private(set) var needsAccessibility = false

    private let queue = DispatchQueue(label: "nexus.pointer")
    private let lock = NSLock()
    private var enabled = false
    private var keyboard = false
    private var dragging = false
    private var dragSent = false
    /// The left button was already held when the pointer left this screen, so a local drag is waiting on it.
    private var dragAtEntry = false
    private var boardAtDown = 0
    private var dropPlan = PointerDropPlan()
    private var dropPeer: UUID?
    private var dropPaths: [String] = []
    private let edgeShield = PointerShield()
    private let pullShield = PointerShield()
    /// The drag pasteboard count when the other computer pressed the button here.
    private var boardAtInject = 0
    /// Files are being carried home from the other computer: the button is held here, not there.
    private var pulling = false
    private let dropSource = PointerDropSource()
    private var languageArmed = false
    private var identity = UUID()
    /// The id in the current announcement and service record. Never the device id.
    private var announcedID = UUID()
    private var name = "Mac"
    private var trusted: Set<UUID> = []
    private var localPublic: Data?
    /// The core's key for a trusted device and a context, or nil when it is not trusted.
    private var agree: ((UUID, Data) -> Data?)?
    /// This run's nonce, in every announcement. Peers seal what they send here with the key for it.
    private let ownNonce = PointerSeal.nonce()
    /// Keys for packets to each peer (from its nonce) and from each peer (from this run's nonce).
    private var sendKeys: [UUID: Data] = [:]
    private var openKeys: [UUID: Data] = [:]
    private var peerNonces: [UUID: Data] = [:]
    private var counter = PointerCounter()
    private var replay = PointerReplay()
    private var hosts: [UUID: String] = [:]
    private var announced: [UUID: String] = [:]
    private let browser = PointerBrowser()
    private var target: UUID?
    private var neighbors: [UUID: PointerNeighbor] = [:]
    private var heard: [UUID: TimeInterval] = [:]
    private var away = false
    private var exitedLeft = false
    private var side: PointerSide = .automatic
    private var receiving = false
    private var spot = PointerSpot(remote: false, x: 0, y: 0)
    private var buttons: Set<UInt8> = []
    private var lastHeard: TimeInterval = 0
    private var lastRemote: TimeInterval = 0
    private var cursorHidden = false
    private var cursorLocked = false
    private var socket: Int32 = -1
    private var receiveThread: Thread?
    private var running = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var tapLoop: CFRunLoop?
    private var tapThread: Thread?
    private var service: NetService?
    private var timer: DispatchSourceTimer?
    private let mark: Int64 = 0x4E585350

    public init() {}

    public func setEnabled(_ on: Bool, id: UUID, name: String) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.identity = id
            self.name = name.isEmpty ? "Mac" : name
            guard on != self.enabled else { return }
            self.enabled = on
            if on {
                self.needsAccessibility = !AXIsProcessTrusted()
                self.onAccessibility?(self.needsAccessibility)
                if self.needsAccessibility {
                    Self.promptAccessibility()
                }
                self.openSocket()
                self.advertise()
                self.startTap()
                self.startTimer()
                self.scheduleBrowse(true)
            } else {
                self.comeHome()
                self.stopTap()
                self.service?.stop()
                self.service = nil
                self.timer?.cancel()
                self.timer = nil
                self.closeSocket()
                self.neighbors.removeAll()
                self.announced.removeAll()
                self.publish()
                self.publishAnnounced()
                self.scheduleBrowse(false)
            }
        }
    }

    public func setKeyboard(_ on: Bool) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.keyboard = on
            if !on {
                self.languageArmed = false
            }
        }
    }

    public func setHosts(_ found: [UUID: String]) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.hosts = found.filter { !$0.value.isEmpty }
        }
    }

    public func setCipher(publicKey: Data?, agree: ((UUID, Data) -> Data?)?) {
        lock.lock()
        localPublic = publicKey?.count == 65 ? publicKey : nil
        self.agree = agree
        lock.unlock()
    }

    public func setTrusted(_ ids: Set<UUID>) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.trusted = ids
            self.dropKeys { !ids.contains($0) }
            if let target = self.target, !ids.contains(target) {
                self.comeHome()
                self.target = nil
            }
            self.neighbors = self.neighbors.filter { ids.contains($0.key) }
            self.publish()
            self.publishAnnounced()
        }
    }

    /// Which edge of this screen leads to the other computer. A pointer already there stays until it comes back.
    public func setSide(_ value: PointerSide) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.side = value
        }
    }

    public func setTarget(_ id: UUID?) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            guard id != self.target else { return }
            self.comeHome()
            self.target = id
        }
    }

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(400))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return }
        let screen = Self.screen()
        send(PointerPacket(kind: .hello, id: identity, width: screen.width, height: screen.height), to: nil)
        let now = Date().timeIntervalSince1970
        let stale = heard.filter { now - $0.value > 3 }.map(\.key)
        for id in stale {
            heard[id] = nil
            neighbors[id] = nil
        }
        if !stale.isEmpty { publish() }
        if away, now - lastHeard > 1 {
            releaseButtons()
            comeHome()
        }
        if receiving, now - lastRemote > 1 {
            showCursor()
            receiving = false
            if let peer = dropPeer {
                dropPeer = nil
                if let action = dropPlan.left(to: peer) {
                    act(action, screen: screen)
                    return
                }
            }
            releaseLocalButtons()
        }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if event.getIntegerValueField(.eventSourceUserData) == mark {
            return Unmanaged.passUnretained(event)
        }
        var swallow = false
        guard lock.try() else { return Unmanaged.passUnretained(event) }
        defer { lock.unlock() }
        guard enabled, !receiving else { return Unmanaged.passUnretained(event) }
        let screen = Self.screen()
        let dx = Int(event.getIntegerValueField(.mouseEventDeltaX))
        let dy = Int(event.getIntegerValueField(.mouseEventDeltaY))
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            if keyboard, away {
                sendKey(type, event)
                swallow = true
            }
        case .leftMouseDown, .leftMouseUp:
            let down = type == .leftMouseDown
            dragging = down
            if down { boardAtDown = dragBoardCount() }
            if !down { dragSent = false }
            if !down, !away, pulling, let peer = dropPeer {
                // The drag carried home ends with this button up, under the real mouse.
                pulling = false
                dropPeer = nil
                pressed.remove(0)
                _ = dropPlan.released(by: peer)
            }
            if away {
                noteButton(0, down: down)
                swallow = true
                if !down, dragAtEntry {
                    // The drag that crossed the edge is still running here. Let its mouse up through over
                    // the shield at the parked edge, so it ends without dropping anything on this Mac.
                    dragAtEntry = false
                    swallow = false
                    let shield = edgeShield
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { shield.hide() }
                }
            }
        case .scrollWheel:
            if away {
                let delta = Int(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
                send(PointerPacket(kind: .scroll, id: identity, x: spot.x, y: spot.y, scroll: delta), to: target)
                swallow = true
            }
        case .rightMouseDown, .rightMouseUp:
            let down = type == .rightMouseDown
            if away {
                noteButton(1, down: down)
                swallow = true
            }
        default:
            if away {
                drive(dx: dx, dy: dy, screen: screen)
                swallow = true
            } else if Self.onScreen(event.location, screen), event.location.x <= screen.minX + 1, dx < 0, side.allows(leftEdge: true) {
                spot = PointerSpot(remote: false, x: 0, y: Self.clamp(Int(event.location.y - screen.minY), 0, screen.height - 1))
                drive(dx: dx, dy: dy, screen: screen)
                swallow = away
            } else if Self.onScreen(event.location, screen), event.location.x >= screen.maxX - 1, dx > 0, side.allows(leftEdge: false) {
                spot = PointerSpot(remote: false, x: screen.width - 1, y: Self.clamp(Int(event.location.y - screen.minY), 0, screen.height - 1))
                drive(dx: dx, dy: dy, screen: screen)
                swallow = away
            } else {
                spot = PointerSpot(
                    remote: false,
                    x: Self.clamp(Int(event.location.x - screen.minX), 0, max(screen.width - 1, 0)),
                    y: Self.clamp(Int(event.location.y - screen.minY), 0, max(screen.height - 1, 0))
                )
            }
        }
        if swallow {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func drive(dx: Int, dy: Int, screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        guard let target, let neighbor = neighbors[target], trusted.contains(target) else { return }
        let cross = PointerEdge.step(spot, dx: dx, dy: dy, localWidth: screen.width, localHeight: screen.height, remoteWidth: neighbor.width, remoteHeight: neighbor.height, homeRight: exitedLeft)
        switch cross {
        case .local(let next):
            spot = next
        case .entered(let next):
            if pulling, let peer = dropPeer {
                // Back over the other computer before the drop: that computer still has its files.
                pulling = false
                dropPeer = nil
                act(dropPlan.left(to: peer), screen: screen)
            }
            spot = next
            exitedLeft = dx < 0
            away = true
            onAway?(true)
            dragAtEntry = dragging
            if dragging {
                // Tell the other computer the button is held, so it can start a drag once the files are there.
                buttons.insert(0)
                showShield(screen)
            }
            send(PointerPacket(kind: .enter, id: identity, x: next.x, y: next.y, button: 0, down: dragging), to: target)
            offerFiles(to: target)
            park(screen)
        case .remote(let next):
            spot = next
            send(PointerPacket(kind: .move, id: identity, x: next.x, y: next.y), to: target)
            park(screen)
        case .returned(let next):
            spot = next
            let carrying = buttons.contains(0) && !dragAtEntry
            send(PointerPacket(kind: .leave, id: identity), to: target)
            away = false
            dragSent = false
            endLocalDrag()
            if carrying {
                // The button went down over the other computer and is still held: whatever it dragged
                // there comes home and is dropped here when the button comes up.
                buttons.remove(0)
                pulling = true
                dropPeer = target
                act(dropPlan.held(by: target, now: Date().timeIntervalSince1970), screen: screen)
            }
            onAway?(false)
            place(next, screen: screen)
        }
    }

    private func offerFiles(to id: UUID) {
        guard dragging, !dragSent, dragBoardCount() != boardAtDown else { return }
        let paths = draggedPaths()
        guard let offer = PointerDrag.offer(entered: true, buttonDown: true, paths: paths, neighbor: id) else { return }
        dragSent = true
        onFiles?(offer.id, offer.paths)
    }

    private func sendKey(_ type: CGEventType, _ event: CGEvent) {
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        var modifiers: UInt8 = 0
        let flags = event.flags
        if flags.contains(.maskShift) { modifiers |= 1 }
        if flags.contains(.maskControl) { modifiers |= 2 }
        if flags.contains(.maskAlternate) { modifiers |= 4 }
        if flags.contains(.maskCommand) { modifiers |= 8 }
        if flags.contains(.maskAlphaShift) { modifiers |= 16 }
        let wire = PointerKeys.macWire(keyCode: code, modifiers: modifiers)
        if wire.code == PointerKeys.language {
            guard type != .keyUp, !languageArmed else { return }
            languageArmed = true
            send(PointerPacket(kind: .key, id: identity, x: Int(PointerKeys.language), down: true), to: target)
            send(PointerPacket(kind: .key, id: identity, x: Int(PointerKeys.language), down: false), to: target)
            return
        }
        languageArmed = false
        if type == .flagsChanged {
            send(PointerPacket(kind: .key, id: identity, x: Int(wire.code), button: wire.modifiers, down: modifierDown(code, flags)), to: target)
            return
        }
        send(PointerPacket(kind: .key, id: identity, x: Int(wire.code), button: wire.modifiers, down: type == .keyDown), to: target)
    }

    private func modifierDown(_ code: UInt16, _ flags: CGEventFlags) -> Bool {
        switch code {
        case 0x38, 0x3C: return flags.contains(.maskShift)
        case 0x3B, 0x3E: return flags.contains(.maskControl)
        case 0x3A, 0x3D: return flags.contains(.maskAlternate)
        case 0x37, 0x36: return flags.contains(.maskCommand)
        default: return true
        }
    }

    private func noteButton(_ button: UInt8, down: Bool) {
        if down {
            buttons.insert(button)
        } else {
            buttons.remove(button)
        }
        let packet = PointerPacket(kind: .button, id: identity, x: spot.x, y: spot.y, button: button, down: down)
        send(packet, to: target)
        if !down {
            send(packet, to: target)
        }
    }

    private func releaseButtons() {
        let held = buttons
        buttons.removeAll()
        for button in held {
            let packet = PointerPacket(kind: .button, id: identity, x: spot.x, y: spot.y, button: button, down: false)
            send(packet, to: target)
            send(packet, to: target)
        }
    }

    private func showShield(_ screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        let x = exitedLeft ? screen.minX : screen.maxX - 2
        let rect = CGRect(x: x, y: screen.minY, width: 2, height: CGFloat(screen.height))
        let shield = edgeShield
        DispatchQueue.main.async { shield.show(rect) }
    }

    /// The pointer came back with the button still held: the local drag goes on here.
    private func endLocalDrag() {
        guard dragAtEntry else { return }
        dragAtEntry = false
        buttons.remove(0)
        let shield = edgeShield
        DispatchQueue.main.async { shield.hide() }
    }

    private func comeHome() {
        if away {
            endLocalDrag()
            releaseButtons()
            send(PointerPacket(kind: .leave, id: identity), to: target)
            away = false
            spot.remote = false
            onAway?(false)
        }
        releaseCursor()
        showCursor()
        receiving = false
    }

    private func receive(_ packet: PointerPacket, host: String) {
        lock.lock()
        defer { lock.unlock() }
        guard enabled, packet.id != identity, trusted.contains(packet.id) else { return }
        let now = Date().timeIntervalSince1970
        heard[packet.id] = now
        if packet.kind == .hello, packet.width > 0, packet.height > 0 {
            let neighbor = PointerNeighbor(id: packet.id, width: packet.width, height: packet.height, host: host)
            let changed = neighbors[packet.id] != neighbor
            neighbors[packet.id] = neighbor
            if changed { publish() }
        }
        if packet.id == target {
            lastHeard = now
        }
        if packet.kind == .hello, packet.id == dropPeer {
            // A drag held still over the target sends no moves. The peer is still there.
            lastRemote = now
        }
        guard packet.kind != .hello else { return }
        if away { return }
        lastRemote = now
        receiving = packet.kind != .leave
        let screen = Self.screen()
        switch packet.kind {
        case .enter, .move:
            receiving = true
            showCursor()
            injectMove(x: packet.x, y: packet.y, screen: screen)
            if packet.kind == .enter, packet.down, packet.button == 0 {
                dropPeer = packet.id
                act(dropPlan.held(by: packet.id, now: now), screen: screen)
            }
        case .button:
            receiving = true
            if packet.button == 0, !packet.down, packet.id == dropPeer {
                dropPeer = nil
                if let action = dropPlan.released(by: packet.id) {
                    act(action, screen: screen)
                    return
                }
                if !pressed.contains(0) { return }
            }
            injectButton(packet, screen: screen)
        case .scroll:
            receiving = true
            injectScroll(packet.scroll)
        case .key:
            receiving = true
            onKey?(UInt16(clamping: packet.x), packet.down, packet.button)
        case .leave:
            showCursor()
            receiving = false
            if dropPeer == nil, pressed.contains(0), sendHome(to: packet.id) {
                return
            }
            if packet.id == dropPeer {
                dropPeer = nil
                if let action = dropPlan.left(to: packet.id) {
                    act(action, screen: screen)
                    return
                }
            }
            releaseLocalButtons()
        case .hello:
            break
        }
    }

    /// The other computer pressed the button here, dragged files, and took the pointer back.
    /// Send the files with it and end the drag here over a shield, so nothing is dropped on this Mac.
    private func sendHome(to peer: UUID) -> Bool {
        guard dragBoardCount() != boardAtInject else { return false }
        let paths = draggedPaths()
        guard !paths.isEmpty else { return false }
        onFiles?(peer, paths)
        let point = CGEvent(source: nil)?.location ?? .zero
        let shield = pullShield
        DispatchQueue.main.async {
            shield.show(CGRect(x: point.x - 48, y: point.y - 48, width: 96, height: 96))
            self.queue.asyncAfter(deadline: .now() + 0.08) {
                self.lock.lock()
                defer { self.lock.unlock() }
                self.releaseLocalButtons()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { shield.hide() }
            }
        }
        return true
    }

    /// Files dragged in by peer are stored and can be dropped.
    public func filesReady(from peer: UUID, paths: [String]) {
        queue.async {
            self.lock.lock()
            defer { self.lock.unlock() }
            let action = self.dropPlan.ready(from: peer, paths: paths, now: Date().timeIntervalSince1970)
            self.act(action, screen: Self.screen())
        }
    }

    private func act(_ action: PointerDropPlan.Action?, screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        guard let action else { return }
        switch action {
        case .start(let paths):
            dropPaths = paths
            let point = CGEvent(source: nil)?.location ?? CGPoint(x: screen.minX, y: screen.minY)
            let source = dropSource
            DispatchQueue.main.async {
                source.prepare(paths: paths, at: point) { [weak self] in
                    self?.queue.async { self?.pressForDrop(at: point) }
                    // The press that starts the drag can miss the start window (the pointer moved, or the button
                    // was down already): no drag began, and the files were lost though their sound played.
                    // Keep them in the save folder instead, as when the button came up early.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                        guard let self, !source.dragging else { return }
                        self.queue.async { self.keepUndragged(paths) }
                    }
                }
            }
        case .drop:
            if !dropPaths.isEmpty && !dropSource.dragging {
                keepUndraggedLocked(dropPaths)
            }
            dropPaths = []
            if pressed.contains(0) {
                let point = CGEvent(source: nil)?.location ?? .zero
                postLeft(down: false, at: point)
            }
        case .cancel:
            dropPaths = []
            let point = CGEvent(source: nil)?.location ?? .zero
            let source = dropSource
            DispatchQueue.main.async {
                source.cancel(at: point)
                self.queue.asyncAfter(deadline: .now() + 0.08) {
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    self.releaseLocalButtons()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { source.close() }
                }
            }
        case .save(let paths):
            let save = onSaveDropped
            DispatchQueue.main.async { save?(paths) }
        }
    }

    /// Files whose drag never began go to the save folder. Runs on `queue`.
    private func keepUndragged(_ paths: [String]) {
        lock.lock()
        defer { lock.unlock() }
        keepUndraggedLocked(paths)
    }

    /// The same, with `lock` held (as in `act`).
    private func keepUndraggedLocked(_ paths: [String]) {
        guard dropPaths == paths else { return }
        dropPaths = []
        let source = dropSource
        let save = onSaveDropped
        DispatchQueue.main.async {
            source.close()
            save?(paths)
        }
    }

    /// Presses the button inside the start window. It begins the drag with the stored files.
    private func pressForDrop(at point: CGPoint) {
        lock.lock()
        defer { lock.unlock() }
        guard dropPlan.dragging else {
            // The button came up while the window was being shown. Keep the files instead.
            let paths = dropPaths
            dropPaths = []
            let source = dropSource
            let save = onSaveDropped
            DispatchQueue.main.async {
                source.close()
                save?(paths)
            }
            return
        }
        postLeft(down: true, at: point)
    }

    private func postLeft(down: Bool, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: down ? .leftMouseDown : .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: mark)
        event.post(tap: .cghidEventTap)
        if down {
            pressed.insert(0)
        } else {
            pressed.remove(0)
        }
    }

    private func injectMove(x: Int, y: Int, screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        let point = CGPoint(x: screen.minX + CGFloat(x), y: screen.minY + CGFloat(y))
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        let type: CGEventType
        let button: CGMouseButton
        if pressed.contains(0) {
            type = .leftMouseDragged
            button = .left
        } else if pressed.contains(1) {
            type = .rightMouseDragged
            button = .right
        } else {
            type = .mouseMoved
            button = .left
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            warp(point)
            return
        }
        event.setIntegerValueField(.eventSourceUserData, value: mark)
        event.post(tap: .cghidEventTap)
        warp(point)
    }

    private func injectButton(_ packet: PointerPacket, screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        let point = CGPoint(x: screen.minX + CGFloat(packet.x), y: screen.minY + CGFloat(packet.y))
        let button: CGMouseButton = packet.button == 1 ? .right : .left
        let type: CGEventType
        switch (packet.button, packet.down) {
        case (1, true): type = .rightMouseDown
        case (1, false): type = .rightMouseUp
        case (_, true): type = .leftMouseDown
        default: type = .leftMouseUp
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: mark)
        if packet.button == 0, packet.down {
            boardAtInject = dragBoardCount()
        }
        event.post(tap: .cghidEventTap)
        if packet.down {
            pressed.insert(packet.button)
        } else {
            pressed.remove(packet.button)
        }
    }

    private var pressed: Set<UInt8> = []

    private func releaseLocalButtons() {
        let screen = Self.screen()
        let held = pressed
        pressed.removeAll()
        // Release where the cursor is. A drag released at the screen corner would drop there.
        let point = CGEvent(source: nil)?.location ?? CGPoint(x: screen.minX, y: screen.minY)
        let x = Int(point.x - screen.minX)
        let y = Int(point.y - screen.minY)
        for button in held {
            injectButton(PointerPacket(kind: .button, id: identity, x: x, y: y, button: button, down: false), screen: screen)
        }
    }

    private func injectScroll(_ delta: Int) {
        guard delta != 0, let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(clamping: delta), wheel2: 0, wheel3: 0) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: mark)
        event.post(tap: .cghidEventTap)
    }

    private func park(_ screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        let mid = screen.minY + CGFloat(screen.height / 2)
        let x = exitedLeft ? screen.minX : screen.maxX - 1
        moveCursor(CGPoint(x: x, y: mid), connected: false)
    }

    private func place(_ spot: PointerSpot, screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) {
        moveCursor(CGPoint(x: screen.minX + CGFloat(spot.x), y: screen.minY + CGFloat(spot.y)), connected: true)
    }

    private func warp(_ point: CGPoint) {
        moveCursor(point, connected: true)
    }

    private func moveCursor(_ point: CGPoint, connected: Bool) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(connected ? 1 : 0)
        cursorLocked = !connected
        let display = CGMainDisplayID()
        CGDisplayHideCursor(display)
        CGDisplayShowCursor(display)
    }

    private func releaseCursor() {
        guard cursorLocked else { return }
        CGAssociateMouseAndMouseCursorPosition(1)
        cursorLocked = false
    }

    private func showCursor() {
        guard cursorHidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        cursorHidden = false
    }

    private func publish() {
        let found = neighbors.values.sorted { $0.host < $1.host }
        DispatchQueue.main.async { [weak self] in self?.onNeighbors?(found) }
    }

    private func advertise() {
        let service = NetService(domain: "local.", type: "_nexusptr._udp.", name: name, port: Int32(PointerPacket.port))
        if let next = presence?() {
            announcedID = next
        }
        let record: [String: Data] = ["id": Data(announcedID.uuidString.utf8), "name": Data(name.utf8)]
        service.setTXTRecord(NetService.data(fromTXTRecord: record))
        service.publish()
        self.service = service
    }

    private func openSocket() {
        guard socket < 0 else { return }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
        var broadcast: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout.size(ofValue: broadcast)))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = PointerPacket.port.bigEndian
        address.sin_addr.s_addr = in_addr_t(0)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                bind(fd, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return
        }
        socket = fd
        running = true
        let thread = Thread { [weak self] in self?.receiveLoop() }
        thread.name = "nexus.pointer.udp"
        thread.start()
        receiveThread = thread
    }

    private func closeSocket() {
        running = false
        if socket >= 0 {
            Darwin.close(socket)
            socket = -1
        }
    }

    /// The announcement carries a rotating id and no public key: a trusted computer reads the id back
    /// through its core and takes the key it stored when this Mac connected.
    private func announce(width: Int, height: Int) {
        guard let key = localPublic, key.count == 65, socket >= 0 else { return }
        if let next = presence?(), next != announcedID {
            announcedID = next
            service?.stop()
            advertise()
        }
        let bytes = [UInt8](PointerSeal.announce(id: announcedID, width: width, height: height, nonce: ownNonce))
        var sent = Set<String>()
        func once(_ host: String) {
            guard sent.insert(host).inserted else { return }
            send(bytes, host: host)
        }
        once("255.255.255.255")
        for neighbor in neighbors.values { once(neighbor.host) }
        for host in hosts.values { once(host) }
        for (id, host) in announced where trusted.contains(id) { once(host) }
    }

    /// Keys for a peer whose announcement carried `nonce`. The core gives them only for a trusted device; a peer
    /// that is not (any more) loses both.
    private func rememberKeys(_ id: UUID, nonce: Data) -> Bool {
        lock.lock()
        let current = agree
        let known = peerNonces[id] == nonce && sendKeys[id] != nil && openKeys[id] != nil
        let own = ownNonce
        lock.unlock()
        if known { return true }
        guard let send = current?(id, PointerSeal.context(nonce)), send.count == 32,
              let open = current?(id, PointerSeal.context(own)), open.count == 32 else {
            lock.lock()
            dropKeys { $0 == id }
            lock.unlock()
            return false
        }
        lock.lock()
        sendKeys[id] = send
        openKeys[id] = open
        peerNonces[id] = nonce
        lock.unlock()
        return true
    }

    /// Call with the lock held.
    private func dropKeys(_ matching: (UUID) -> Bool) {
        for id in sendKeys.keys where matching(id) { sendKeys[id] = nil }
        for id in openKeys.keys where matching(id) { openKeys[id] = nil }
        for id in peerNonces.keys where matching(id) { peerNonces[id] = nil }
    }

    private func openSealed(_ data: Data) -> PointerPacket? {
        lock.lock()
        defer { lock.unlock() }
        return PointerPacket.openMatching(data, keys: openKeys, replay: &replay)
    }

    private static func hostText(_ address: sockaddr_in) -> String {
        var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var copy = address.sin_addr
        inet_ntop(AF_INET, &copy, &host, socklen_t(INET_ADDRSTRLEN))
        return String(cString: host)
    }

    private func receiveLoop() {
            var buffer = [UInt8](repeating: 0, count: 256)
        while running, socket >= 0 {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                    recvfrom(socket, &buffer, buffer.count, 0, raw, &length)
                }
            }
            guard count > 0 else { continue }
            let data = Data(buffer.prefix(count))
            if let announced = PointerSeal.readAnnouncement(data) {
                let id = resolve?(announced.id) ?? announced.id
                if id != identity, rememberKeys(id, nonce: announced.nonce), announced.width > 0, announced.height > 0 {
                    let hello = PointerPacket(kind: .hello, id: id, width: announced.width, height: announced.height)
                    queue.async { self.receive(hello, host: Self.hostText(address)) }
                }
                continue
            }
            guard let packet = openSealed(data) else { continue }
            var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var copy = address.sin_addr
            inet_ntop(AF_INET, &copy, &host, socklen_t(INET_ADDRSTRLEN))
            let text = String(cString: host)
            queue.async { self.receive(packet, host: text) }
        }
    }

    private func send(_ packet: PointerPacket, to id: UUID?) {
        guard socket >= 0 else { return }
        if packet.kind == .hello {
            announce(width: packet.width, height: packet.height)
            return
        }
        guard let id, let key = sendKeys[id], let sealed = PointerPacket.seal(packet, key: key, counter: counter.next()) else { return }
        let bytes = [UInt8](sealed)
        if let neighbor = neighbors[id] {
            send(bytes, host: neighbor.host)
            return
        }
        var sent = Set<String>()
        func once(_ host: String) {
            guard sent.insert(host).inserted else { return }
            send(bytes, host: host)
        }
        once("255.255.255.255")
        for neighbor in neighbors.values where neighbor.id != identity {
            once(neighbor.host)
        }
        for host in hosts.values {
            once(host)
        }
        for (id, host) in announced where trusted.contains(id) {
            once(host)
        }
    }

    private func scheduleBrowse(_ on: Bool) {
        let id = identity
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if on {
                self.browser.selfID = id
                self.browser.onPeers = { [weak self] peers in
                    self?.queue.async { self?.noteServices(peers) }
                }
                self.browser.start()
            } else {
                self.browser.onPeers = nil
                self.browser.stop()
            }
        }
    }

    private func noteServices(_ peers: [PointerService]) {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else {
            announced.removeAll()
            publishAnnounced()
            return
        }
        var next: [UUID: String] = [:]
        for peer in peers where peer.id != identity {
            next[peer.id] = peer.host
        }
        announced = next
        publishAnnounced()
    }

    private func publishAnnounced() {
        let ids = Set(announced.filter { trusted.contains($0.key) && $0.key != identity }.keys)
        DispatchQueue.main.async { [weak self] in self?.onAnnounced?(ids) }
    }

    private func send(_ bytes: [UInt8], host: String) {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = PointerPacket.port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return }
        _ = bytes.withUnsafeBytes { raw in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rawAddress in
                    sendto(socket, raw.baseAddress, bytes.count, 0, rawAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func startTap() {
        guard tap == nil else { return }
        let mask = [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
            .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let user = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, user in
            guard let user else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<SharedPointerEngine>.fromOpaque(user).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = engine.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return engine.handle(type: type, event: event)
        }, userInfo: user) else {
            needsAccessibility = true
            onAccessibility?(true)
            return
        }
        self.tap = tap
        tapSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let thread = Thread { [weak self] in
            guard let self, let source = self.tapSource else { return }
            self.tapLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(self.tapLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "nexus.pointer.tap"
        thread.start()
        tapThread = thread
    }

    private func stopTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let loop = tapLoop { CFRunLoopStop(loop) }
        tap = nil
        tapSource = nil
        tapLoop = nil
        tapThread = nil
    }

    private static func promptAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private static func onScreen(_ point: CGPoint, _ screen: (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat)) -> Bool {
        point.y >= screen.minY && point.y < screen.minY + CGFloat(screen.height)
    }

    private static func screen() -> (width: Int, height: Int, minX: CGFloat, minY: CGFloat, maxX: CGFloat) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        return (max(Int(bounds.width), 1), max(Int(bounds.height), 1), bounds.minX, bounds.minY, bounds.maxX)
    }

    private static func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(max(value, low), max(low, high))
    }
}

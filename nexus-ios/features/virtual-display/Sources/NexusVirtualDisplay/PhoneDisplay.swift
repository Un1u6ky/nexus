import AVFoundation
import CoreMedia
import SwiftUI
import UIKit

/// The iPhone as one more monitor of a Mac, Windows, or Linux computer. The computer presses Add Display, the
/// phone finds it, and Use as Display fills the phone's screen, in landscape, with the computer's new monitor.
/// The picture and the touches travel over NXRD, as between two computers. The phone is only ever the display.
@MainActor
final class PhoneDisplay: ObservableObject {
    @Published private(set) var peers: [DisplayPeer] = []
    @Published private(set) var desktopPeers: [DisplayPeer] = []
    /// The computer whose monitor fills the screen, or is being asked for. Nil while the page is shown.
    @Published var showing: DisplayPeer?
    @Published private(set) var connected = false
    @Published private(set) var status = ""
    @Published private(set) var framesPerSecond = 0

    /// The core's key for one screen session with a trusted computer (`nexus_udp_key`).
    var key: ((UUID, Data) -> Data?)?
    /// This phone's rotating id, to announce instead of its device id.
    var presence: (() -> UUID?)?
    var resolve: ((UUID) -> UUID)? {
        didSet { probe.resolve = resolve }
    }
    var onShowingChanged: (() -> Void)?
    var directPorts: [UUID: UInt16] = [:] {
        didSet { if oldValue != directPorts { routesChanged() } }
    }

    private(set) var viewer: DesktopViewer?
    private var computers: [(id: UUID, name: String, host: String)] = []
    private var found: [DisplayPeer] = []
    private let probe = DisplayProbe()
    private var timer: Timer?
    private var looking = 0

    init() {
        probe.onPeers = { [weak self] found in
            self?.found = found
            self?.publish()
        }
    }

    /// The trusted computers that are online, with the addresses the file session knows.
    func setComputers(_ list: [(id: UUID, name: String, host: String)]) {
        computers = list
        routesChanged()
    }

    private func routesChanged() {
        publish()
        if looking > 0 && showing == nil { sendProbe() }
    }

    /// The page with the list is on screen: ask the computers every 3 seconds.
    func startLooking() {
        looking += 1
        guard timer == nil else { return }
        sendProbe()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sendProbe() }
        }
    }

    func stopLooking() {
        looking = max(0, looking - 1)
        guard looking == 0, showing == nil else { return }
        timer?.invalidate()
        timer = nil
        probe.stop()
    }

    /// Asks the computer for a monitor the size of this screen and opens the full-screen picture.
    func use(_ peer: DisplayPeer, virtual: Bool = true) {
        guard peer.virtual == virtual else { return }
        disconnect()
        let viewer = DesktopViewer()
        let key = key
        viewer.setIdentity(publicKey: nil) { id, context in key?(id, context) }
        viewer.localID = presence?() ?? UUID()
        viewer.onConnected = { [weak self] in
            self?.connected = true
            self?.status = String(localized: "Connected.")
        }
        viewer.onStatus = { [weak self] text in
            // Before an accept the only status is a refusal: the computer said no.
            self?.status = text
            self?.close(keepStatus: true)
        }
        viewer.onStopped = { [weak self] in
            self?.status = virtual ? String(localized: "The computer removed the display.") : String(localized: "The computer stopped sharing its screen.")
            self?.close(keepStatus: true)
        }
        viewer.onFps = { [weak self] fps in self?.framesPerSecond = fps }
        // The monitor stops at the Dynamic Island or the notch, and as far from the other edge, where the corners
        // are as round: neither strip is part of it.
        let pixels = UIScreen.main.nativeBounds.size
        let cut = 2 * Int((DisplayCanvasView.islandInset() * UIScreen.main.nativeScale).rounded())
        let size = DisplayPlan.size(width: max(Int(pixels.width), Int(pixels.height)) - cut, height: min(Int(pixels.width), Int(pixels.height)))
        do {
            try viewer.open(host: peer.host, port: peer.port, remoteID: peer.id, display: virtual ? size : nil)
        } catch {
            status = String(localized: "Nexus could not open the display connection.")
            return
        }
        self.viewer = viewer
        connected = false
        framesPerSecond = 0
        status = virtual ? String(localized: "Waiting for \(peer.name) to allow the display…") : String(localized: "Waiting for \(peer.name) to allow screen sharing…")
        showing = peer
        onShowingChanged?()
    }

    /// Ends the session: the computer hears a reject and removes the monitor.
    func disconnect() {
        close(keepStatus: false)
    }

    private func close(keepStatus: Bool) {
        let current = viewer
        viewer = nil
        current?.onPicture = nil
        current?.close()
        connected = false
        framesPerSecond = 0
        if !keepStatus { status = "" }
        if showing != nil {
            showing = nil
            onShowingChanged?()
        }
        if looking == 0 {
            timer?.invalidate()
            timer = nil
            probe.stop()
        }
    }

    private func sendProbe() {
        let targets = DisplayPlan.targets(computers.map { (id: $0.id, host: $0.host) })
        probe.send(targets, localID: presence?() ?? UUID(), directPorts: directPorts)
    }

    private func publish() {
        let next = computers.compactMap { computer -> DisplayPeer? in
            guard var peer = found.first(where: { $0.id == computer.id }) else { return nil }
            guard DisplayPlan.current(host: peer.host, port: peer.port, addresses: computer.host,
                                      directPort: directPorts[peer.id]) else { return nil }
            peer.name = computer.name
            return peer
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let displays = next.filter(\.virtual)
        let desktops = next.filter { !$0.virtual }
        if displays != peers { peers = displays }
        if desktops != desktopPeers { desktopPeers = desktops }
    }
}

/// The Display section of the Media tab: the computers that offer a monitor, each with Use as Display.
struct DisplaySection: View {
    @ObservedObject var display: PhoneDisplay
    var device: UUID? = nil
    var virtual = true
    var use: (DisplayPeer) -> Void

    var body: some View {
        let peers = (virtual ? display.peers : display.desktopPeers).filter { device == nil || $0.id == device }
        Section {
            if peers.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(virtual ? LocalizedStringKey("Press Add Display in Nexus on a Mac, Windows, or Linux computer, and it shows up here.") : LocalizedStringKey("Start screen sharing in Nexus on a trusted computer to connect here."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(peers) { peer in
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Color.teal.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text(peer.name)
                            .fontWeight(.medium)
                        Spacer()
                        Button(virtual ? LocalizedStringKey("Use as Display") : LocalizedStringKey("Connect")) { use(peer) }
                            .disabled(display.showing != nil)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            if !display.status.isEmpty, display.showing == nil {
                Text(display.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(virtual ? LocalizedStringKey("Second display") : LocalizedStringKey("Remote desktop"))
        } footer: {
            if UIDevice.current.userInterfaceIdiom != .pad {
                Text("Three fingers show Disconnect.")
            }
        }
        .onAppear { display.startLooking() }
        .onDisappear { display.stopLooking() }
    }
}

/// The computer's monitor over the whole screen, in landscape.
struct DisplayFullScreen: View {
    @ObservedObject var display: PhoneDisplay
    let peer: DisplayPeer
    @State private var barShown = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let viewer = display.viewer {
                DisplayCanvas(viewer: viewer) {
                    withAnimation(.easeInOut(duration: 0.2)) { barShown.toggle() }
                }
                .ignoresSafeArea()
            }
            if !display.connected {
                VStack(spacing: 16) {
                    ProgressView()
                        .tint(.white)
                    Text(display.status)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button("Cancel", role: .cancel) { display.disconnect() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
                .padding(32)
            } else if barShown {
                VStack {
                    HStack(spacing: 14) {
                        Text(peer.name)
                            .fontWeight(.semibold)
                        Text("\(Int(display.framesPerSecond)) fps")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Spacer()
                        if UIDevice.current.userInterfaceIdiom == .pad {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { barShown = false }
                            } label: { Image(systemName: "chevron.up") }
                            .accessibilityLabel("Hide controls")
                        } else {
                            Text("Three fingers hide this bar.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Button("Disconnect", role: .destructive) { display.disconnect() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 12)
                    .padding(.horizontal, 24)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { barShown = true }
                        } label: { Image(systemName: "ellipsis.circle.fill").font(.title2) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Show controls")
                        .padding()
                    }
                    Spacer()
                }
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { OrientationLock.set(.landscape) }
        .onDisappear { OrientationLock.set(.allButUpsideDown) }
        .task(id: display.connected) {
            // The bar shows for a moment when the picture starts, then gives the whole screen to the computer.
            guard display.connected else { return }
            barShown = true
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            withAnimation(.easeInOut(duration: 0.3)) { barShown = false }
        }
    }
}

/// Lets the window turn only to landscape while a virtual display or the phone trackpad is on screen.
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown

    @MainActor
    static func set(_ next: UIInterfaceOrientationMask, preferred: UIInterfaceOrientationMask? = nil) {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        mask = next
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: preferred ?? (next == .landscape ? .landscape : .portrait))) { _ in }
        }
    }
}

final class NexusAppDelegate: NSObject, UIApplicationDelegate {
    static var restoreBluetooth: (() -> Void)?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let centrals = options?[.bluetoothCentrals] as? [String], centrals.contains(NotificationBleClient.restorationID) {
            Self.restoreBluetooth?()
        }
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : OrientationLock.mask
    }
}

private struct DisplayCanvas: UIViewRepresentable {
    let viewer: DesktopViewer
    let menu: () -> Void

    func makeUIView(context: Context) -> DisplayCanvasView {
        let view = DisplayCanvasView()
        view.attach(viewer)
        view.onMenu = menu
        return view
    }

    func updateUIView(_ view: DisplayCanvasView, context: Context) {
        view.onMenu = menu
        if view.viewer !== viewer { view.attach(viewer) }
    }
}

/// Shows the decoded pictures through AVSampleBufferDisplayLayer and draws the computer's pointer over them.
/// Windows and Linux send the pointer apart from the picture; the Mac draws it into the picture itself.
final class DisplayCanvasView: UIView {
    private final class PictureView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    }

    private(set) weak var viewer: DesktopViewer?
    var onMenu: (() -> Void)?
    private let pictureView = PictureView()
    private var displayLayer: AVSampleBufferDisplayLayer { pictureView.layer as! AVSampleBufferDisplayLayer }
    private let cursorLayer = CALayer()
    private var cursorGeneration = -1
    private var pictureSize = CGSize(width: 16, height: 9)
    private var mouse = TouchMouse()
    private var holdTimer: Timer?
    private var pointerLink: CADisplayLink?
    private var pointerButton: UInt8?
    private var heldKeys: Set<UInt16> = []
    private var scrollY: CGFloat = 0
    override var canBecomeFirstResponder: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        pictureView.isUserInteractionEnabled = false
        pictureView.backgroundColor = .black
        addSubview(pictureView)
        displayLayer.videoGravity = .resizeAspect
        cursorLayer.anchorPoint = .zero
        cursorLayer.isHidden = true
        layer.addSublayer(cursorLayer)
        mouse.scale = Double(UIScreen.main.scale)
        if UIDevice.current.userInterfaceIdiom == .pad {
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
            let scroll = UIPanGestureRecognizer(target: self, action: #selector(pointerScroll(_:)))
            scroll.allowedScrollTypesMask = .all
            scroll.allowedTouchTypes = []
            addGestureRecognizer(scroll)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(_ viewer: DesktopViewer) {
        self.viewer = viewer
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        viewer.onPicture = { [weak self] in self?.showLatest() }
    }

    /// The pointer moves in packets of its own, also while the picture stands still, so it is drawn on every
    /// refresh of the screen and not only with a new picture.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        pointerLink?.invalidate()
        pointerLink = nil
        guard window != nil else {
            holdTimer?.invalidate()
            holdTimer = nil
            releaseKeys()
            if let button = pointerButton {
                perform([.button(button, down: false, x: Double(bounds.midX), y: Double(bounds.midY))])
                pointerButton = nil
            }
            return
        }
        if canBecomeFirstResponder { becomeFirstResponder() }
        let link = CADisplayLink(target: PointerTick(self), selector: #selector(PointerTick.tick))
        link.add(to: .main, forMode: .common)
        pointerLink = link
    }

    fileprivate func refreshPointer() {
        updateCursor()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pictureView.frame = pictureArea
        updateCursor()
    }

    /// How far the Dynamic Island or the notch reaches into the screen, in points; 0 on a phone without one.
    @MainActor
    static func islandInset() -> CGFloat {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return 0 }
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        guard let insets = window?.safeAreaInsets else { return 0 }
        // A phone with a home button has only the 20-point status bar on top.
        let inset = max(insets.top, insets.left, insets.right)
        return inset > 24 ? inset : 0
    }

    /// The screen but the strip beside the island and one as wide at the other end, under the round corners.
    private var pictureArea: CGRect {
        let inset = Self.islandInset()
        guard inset > 0, bounds.width > bounds.height else { return bounds }
        return bounds.insetBy(dx: inset, dy: 0)
    }

    private func showLatest() {
        guard let viewer, let (buffer, width, height) = viewer.frames.load() else { return }
        pictureSize = CGSize(width: width, height: height)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format) == noErr, let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sample)
        updateCursor()
    }

    /// Where the picture sits in the view: the monitor has this screen's shape, so it fills it but for rounding.
    private var pictureRect: CGRect {
        AVMakeRect(aspectRatio: pictureSize, insideRect: pictureArea)
    }

    private func updateCursor() {
        guard let frame = viewer?.cursorFrame(), frame.visible, frame.width > 1, frame.height > 1,
              frame.pixels.count == frame.width * frame.height * 4 else {
            if !cursorLayer.isHidden { cursorLayer.isHidden = true }
            return
        }
        let rect = pictureRect
        let scale = rect.width / max(pictureSize.width, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if frame.generation != cursorGeneration {
            cursorLayer.contents = Self.image(frame)
            cursorGeneration = frame.generation
        }
        cursorLayer.frame = CGRect(
            x: rect.minX + CGFloat(frame.x - frame.hotX) * scale,
            y: rect.minY + CGFloat(frame.y - frame.hotY) * scale,
            width: CGFloat(frame.width) * scale,
            height: CGFloat(frame.height) * scale
        )
        cursorLayer.isHidden = false
        CATransaction.commit()
    }

    /// The pointer arrives as BGRA with straight alpha; Core Graphics wants it premultiplied.
    private static func image(_ frame: DesktopCursorFrame) -> CGImage? {
        var bytes = [UInt8](frame.pixels)
        var index = 0
        while index + 3 < bytes.count {
            let alpha = UInt16(bytes[index + 3])
            bytes[index] = UInt8(UInt16(bytes[index]) * alpha / 255)
            bytes[index + 1] = UInt8(UInt16(bytes[index + 1]) * alpha / 255)
            bytes[index + 2] = UInt8(UInt16(bytes[index + 2]) * alpha / 255)
            index += 4
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: frame.width,
            height: frame.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: frame.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first(where: { $0.type == .indirectPointer }) {
            becomeFirstResponder()
            let point = touch.location(in: self)
            let button: UInt8 = event?.buttonMask.contains(.secondary) == true ? 1 : 0
            pointerButton = button
            perform([.button(button, down: true, x: point.x, y: point.y)])
        } else {
            if canBecomeFirstResponder { becomeFirstResponder() }
            follow(event)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first(where: { $0.type == .indirectPointer }) {
            let point = touch.location(in: self)
            perform([.move(x: point.x, y: point.y)])
        } else { follow(event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let button = pointerButton, let touch = touches.first(where: { $0.type == .indirectPointer }) {
            let point = touch.location(in: self)
            perform([.button(button, down: false, x: point.x, y: point.y)])
            pointerButton = nil
        } else { follow(event) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        let point = gesture.location(in: self)
        perform([.move(x: point.x, y: point.y)])
    }

    @objc private func pointerScroll(_ gesture: UIPanGestureRecognizer) {
        let y = gesture.translation(in: self).y
        if gesture.state == .began { scrollY = 0 }
        let delta = Int((y - scrollY) * UIScreen.main.scale)
        if delta != 0 {
            perform([.scroll(DisplayPlan.scrollDelta(delta))])
            scrollY = y
        }
        if gesture.state == .ended || gesture.state == .cancelled { scrollY = 0 }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !sendKeys(presses, down: true) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !sendKeys(presses, down: false) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseKeys()
        super.pressesCancelled(presses, with: event)
    }

    private func releaseKeys() {
        for key in heldKeys { viewer?.key(key, down: false) }
        heldKeys.removeAll()
    }

    override func resignFirstResponder() -> Bool {
        releaseKeys()
        return super.resignFirstResponder()
    }

    private func sendKeys(_ presses: Set<UIPress>, down: Bool) -> Bool {
        guard canBecomeFirstResponder, let viewer else { return false }
        var sent = false
        for press in presses {
            guard let key = press.key, let code = DisplayKeyboard.macCode(for: key.keyCode.rawValue) else { continue }
            var modifiers: UInt8 = 0
            if key.modifierFlags.contains(.shift) { modifiers |= 1 }
            if key.modifierFlags.contains(.control) { modifiers |= 2 }
            if key.modifierFlags.contains(.alternate) { modifiers |= 4 }
            if key.modifierFlags.contains(.command) { modifiers |= 8 }
            if key.modifierFlags.contains(.alphaShift) { modifiers |= 16 }
            viewer.key(code, down: down, modifiers: modifiers)
            if down { heldKeys.insert(code) } else { heldKeys.remove(code) }
            sent = true
        }
        return sent
    }

    private func follow(_ event: UIEvent?) {
        let all = event?.allTouches ?? []
        let down = all.filter { $0.phase != .ended && $0.phase != .cancelled }
        let points = (down.isEmpty ? all : down).map { $0.location(in: self) }
        guard !points.isEmpty else { return }
        let x = Double(points.map(\.x).reduce(0, +)) / Double(points.count)
        let y = Double(points.map(\.y).reduce(0, +)) / Double(points.count)
        if down.isEmpty {
            perform(mouse.ended(x: x, y: y))
        } else {
            perform(mouse.touches(down.count, x: x, y: y, at: ProcessInfo.processInfo.systemUptime))
        }
        updateHoldTimer()
    }

    private func updateHoldTimer() {
        if mouse.isPending {
            guard holdTimer == nil else { return }
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.perform(self.mouse.tick(at: ProcessInfo.processInfo.systemUptime))
                if !self.mouse.isPending {
                    self.holdTimer?.invalidate()
                    self.holdTimer = nil
                }
            }
        } else {
            holdTimer?.invalidate()
            holdTimer = nil
        }
    }

    private func perform(_ actions: [TouchAction]) {
        guard let viewer else { return }
        let rect = pictureRect
        for action in actions {
            switch action {
            case let .move(x, y):
                viewer.move(viewX: CGFloat(x) - rect.minX, viewY: CGFloat(y) - rect.minY, viewWidth: rect.width, viewHeight: rect.height)
            case let .button(button, down, x, y):
                viewer.button(button, down: down, viewX: CGFloat(x) - rect.minX, viewY: CGFloat(y) - rect.minY, viewWidth: rect.width, viewHeight: rect.height)
            case let .scroll(delta):
                viewer.scroll(delta)
            case .menu:
                onMenu?()
            }
        }
    }
}

/// CADisplayLink holds its target strongly; this one holds the view weakly, so the view can go away.
private final class PointerTick: NSObject {
    weak var view: DisplayCanvasView?

    init(_ view: DisplayCanvasView) {
        self.view = view
    }

    @objc func tick() {
        view?.refreshPointer()
    }
}

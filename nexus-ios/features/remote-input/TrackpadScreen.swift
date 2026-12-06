import SwiftUI
import UIKit

@MainActor
final class TrackpadOutput: ObservableObject {
    var write: ((InputMessage) async -> Bool)?
    var failed: (() -> Void)?
    private var queue: [InputMessage] = []
    private var running = false
    private var scheduled: Task<Void, Never>?

    func send(_ event: InputMessage) {
        if event.kind == "release" { queue.removeAll() }
        let motion = event.kind == "move" || event.kind == "scroll"
        if motion, let last = queue.last, last.kind == event.kind {
            queue[queue.count - 1] = InputMessage(kind: event.kind, dx: (last.dx ?? 0) + (event.dx ?? 0), dy: (last.dy ?? 0) + (event.dy ?? 0))
        } else {
            queue.append(event)
        }
        if !running, scheduled == nil || !motion {
            scheduled?.cancel()
            scheduled = Task {
                if motion { try? await Task.sleep(nanoseconds: 16_666_667) }
                guard !Task.isCancelled else { return }
                scheduled = nil
                await drain()
            }
        }
    }

    private func drain() async {
        guard !running else { return }
        running = true
        defer { running = false }
        while !queue.isEmpty {
            var next = queue.removeFirst()
            let motion = next.kind == "move" || next.kind == "scroll"
            if motion {
                let x = next.dx ?? 0, y = next.dy ?? 0
                next = next.kind == "move" ? .move(x, y) : .scroll(x, y)
                if abs(x) > InputMessage.maxStep || abs(y) > InputMessage.maxStep {
                    queue.insert(InputMessage(kind: next.kind, dx: x - (next.dx ?? 0), dy: y - (next.dy ?? 0)), at: 0)
                }
            }
            guard await write?(next) == true else {
                queue.removeAll()
                failed?()
                return
            }
            if motion, queue.first?.kind == next.kind { try? await Task.sleep(nanoseconds: 16_666_667) }
        }
    }
}

struct TrackpadScreen: View {
    @ObservedObject var hub: FeatureHub
    let peer: UUID
    let awake: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var output = TrackpadOutput()
    @AppStorage("trackpad.buttons") private var buttons = true
    @AppStorage("trackpad.swap") private var swap = false
    @AppStorage("trackpad.natural") private var natural = true
    @AppStorage("trackpad.haptic") private var haptic = true
    @AppStorage("trackpad.speed") private var speed = 1.0
    @State private var previousOrientation: UIInterfaceOrientationMask = .portrait
    @State private var previousMask: UIInterfaceOrientationMask = .allButUpsideDown
    @State private var keyboard = false
    @State private var settings = false
    @State private var pressed: Set<InputButton> = []
    @State private var switchingWindows = false

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    if hub.trackpadReady {
                        if buttons {
                            HStack(spacing: 1) {
                                ForEach(InputButton.layout, id: \.self) { button in
                                    let logical = button.swapped(swap)
                                    TrackpadButton(label: logical.title, change: { down in
                                        emit(.button(button, down: down))
                                    }, activate: { emit(.click(button)) })
                                    .frame(width: button == .middle ? max(44, geo.size.width * 0.2) : nil)
                                    .background(pressed.contains(logical) ? Color.accentColor.opacity(0.55) : Color(uiColor: .secondarySystemFill))
                                }
                            }.frame(height: 48)
                        }
                        TouchSurface(speed: speed, natural: natural, zoom: hub.trackpadZoom, windowSwitcher: hub.trackpadWindowSwitcher, event: emit)
                            .accessibilityLabel(Text("Trackpad"))
                    } else {
                        VStack(spacing: 16) {
                            if let error = hub.trackpadError { Text(error) } else { ProgressView() }
                            Button("Retry") { hub.openTrackpad(peer) }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if keyboard, hub.trackpadReady { TrackpadKeyboard(event: emit).frame(height: 1) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { keyboard.toggle() } label: { Label("Keyboard", systemImage: "keyboard") }
                    Button { release(); buttons.toggle() } label: { Label(buttons ? String(localized: "With buttons") : String(localized: "Without buttons"), systemImage: buttons ? "computermouse.fill" : "computermouse") }
                    Button { release(); settings = true } label: { Label("Settings", systemImage: "slider.horizontal.3") }
                }
            }
            .sheet(isPresented: $settings) {
                NavigationStack {
                    Form {
                        Toggle("Swap mouse buttons", isOn: $swap)
                        Toggle("Natural scrolling", isOn: $natural)
                        Toggle("Click vibration", isOn: $haptic)
                        Section("Cursor speed") { Slider(value: $speed, in: 0.25...3, step: 0.25) }
                    }.navigationTitle("Trackpad")
                    .toolbar { Button("Done") { settings = false } }
                }.presentationDetents([.medium])
            }
        }
        .onAppear {
            previousMask = OrientationLock.mask
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            switch scene?.interfaceOrientation {
            case .landscapeLeft: previousOrientation = .landscapeLeft
            case .landscapeRight: previousOrientation = .landscapeRight
            default: previousOrientation = .portrait
            }
            OrientationLock.set(.landscape)
            let writer = hub.writeInput
            output.write = { message in
                guard let json = FeatureWire.encode(message) else { return false }
                return await writer?(json, peer) == true
            }
            output.failed = { [weak hub] in
                guard hub?.trackpadPeer == peer else { return }
                hub?.trackpadReady = false
                hub?.trackpadError = String(localized: "Connection lost.")
            }
            awake(true)
            hub.openTrackpad(peer)
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { awake(true); hub.openTrackpad(peer) }
            else { release(); hub.trackpadReady = false; awake(false) }
        }
        .onChange(of: hub.trackpadReady) { _, ready in if !ready { release() } }
        .onDisappear {
            release()
            hub.trackpadPeer = nil
            awake(false)
            OrientationLock.set(previousMask, preferred: previousOrientation)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled || !hub.trackpadReady { continue }
                if let button = pressed.first { output.send(.button(button, down: true)) }
                if switchingWindows { output.send(.windowSwitch(.hold)) }
            }
        }
    }

    private func release() {
        pressed.removeAll()
        switchingWindows = false
        output.send(.release)
    }

    private func emit(_ event: InputMessage) {
        guard phase == .active, hub.trackpadReady else { return }
        if event.kind == "space" && !hub.trackpadSpaces { return }
        if let action = event.action {
            switchingWindows = action == .next || action == .previous
        }
        var message = event
        if let button = InputButton(rawValue: event.button ?? "") {
            let logical = button.swapped(swap)
            message.button = logical.rawValue
            if event.down == true { pressed.insert(logical) }
            if event.down == false { pressed.remove(logical) }
            if haptic && event.down != false { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        output.send(message)
    }
}

private extension InputButton {
    static let layout: [Self] = [.left, .middle, .right]
    var title: String {
        switch self {
        case .left: String(localized: "Left mouse button")
        case .middle: String(localized: "Middle mouse button")
        case .right: String(localized: "Right mouse button")
        }
    }
}

private struct TrackpadButton: UIViewRepresentable {
    let label: String
    let change: (Bool) -> Void
    let activate: () -> Void
    class ButtonView: UIView {
        var change: ((Bool) -> Void)?
        var activate: (() -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { change?(true) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { change?(false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { change?(false) }
        override func accessibilityActivate() -> Bool { activate?(); return true }
    }
    func makeUIView(context: Context) -> ButtonView { ButtonView() }
    func updateUIView(_ ui: ButtonView, context: Context) {
        ui.change = change; ui.activate = activate
        ui.isAccessibilityElement = true; ui.accessibilityLabel = label; ui.accessibilityTraits = .button
    }
}

private struct TrackpadKeyboard: UIViewRepresentable {
    let event: (InputMessage) -> Void
    class Keyboard: UITextField, UITextFieldDelegate {
        var send: ((InputMessage) -> Void)?
        override func deleteBackward() {
            if markedTextRange != nil || !(text ?? "").isEmpty { super.deleteBackward() }
            else { send?(.key(.backspace)) }
        }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool { send?(.key(.enter)); return false }
        @objc func changed() {
            guard markedTextRange == nil, let value = text, !value.isEmpty else { return }
            InputMessage.typing(value).forEach { send?($0) }
            text = ""
        }
    }
    func makeUIView(context: Context) -> Keyboard {
        let view = Keyboard()
        view.delegate = view; view.autocorrectionType = .no; view.autocapitalizationType = .none
        view.addTarget(view, action: #selector(Keyboard.changed), for: .editingChanged)
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }
    func updateUIView(_ ui: Keyboard, context: Context) { ui.send = event }
}

private struct TouchSurface: UIViewRepresentable {
    let speed: Double
    let natural: Bool
    let zoom: Bool
    let windowSwitcher: Bool
    let event: (InputMessage) -> Void
    func makeUIView(context: Context) -> Pad { Pad() }
    func updateUIView(_ pad: Pad, context: Context) {
        pad.speed = speed; pad.direction = natural ? -1 : 1; pad.send = event
        pad.gesture.zoomEnabled = zoom
        pad.gesture.windowSwitcher = windowSwitcher
    }
    static func dismantleUIView(_ ui: Pad, coordinator: ()) { ui.stopInertia() }

    final class Pad: UIView {
        var speed = 1.0, direction = -1.0
        var send: ((InputMessage) -> Void)?
        private var contacts = Set<UITouch>()
        fileprivate var gesture = TrackpadGesture()
        private var holdTask: Task<Void, Never>?
        var inertia: CADisplayLink?
        var velocity = CGPoint.zero
        override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = true
            backgroundColor = .secondarySystemBackground
        }
        required init?(coder: NSCoder) { nil }

        private var centroid: CGPoint {
            guard !contacts.isEmpty else { return .zero }
            let sum = contacts.reduce(CGPoint.zero) { total, touch in
                let p = touch.location(in: self)
                return CGPoint(x: total.x + p.x, y: total.y + p.y)
            }
            return CGPoint(x: sum.x / CGFloat(contacts.count), y: sum.y / CGFloat(contacts.count))
        }

        private var span: Double {
            let points = contacts.map { $0.location(in: self) }
            guard points.count == 2 else { return 0 }
            return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
        }

        private func deliver(_ events: [InputMessage]) {
            for event in events { send?(event) }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            stopInertia()
            holdTask?.cancel()
            contacts.formUnion(touches)
            deliver(gesture.contacts(contacts.count, at: centroid, time: ProcessInfo.processInfo.systemUptime, span: span))
            if contacts.count == 1 {
                holdTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard !Task.isCancelled, let self else { return }
                    deliver(gesture.hold())
                }
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            deliver(gesture.motion(to: centroid, time: ProcessInfo.processInfo.systemUptime, speed: speed, direction: direction, span: span))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            holdTask?.cancel()
            let now = ProcessInfo.processInfo.systemUptime
            let coastVelocity = gesture.inertia(at: now)
            contacts.subtract(touches)
            deliver(gesture.contacts(contacts.count, at: centroid, time: now))
            if contacts.isEmpty, hypot(coastVelocity.x, coastVelocity.y) > 15 {
                velocity = coastVelocity
                inertia = CADisplayLink(target: self, selector: #selector(coast))
                inertia?.preferredFramesPerSecond = 60
                inertia?.add(to: .main, forMode: .common)
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            holdTask?.cancel()
            contacts.removeAll()
            deliver(gesture.cancel())
            stopInertia()
        }
        @objc func coast(_ link: CADisplayLink) {
            let dt = min(0.05, link.targetTimestamp - link.timestamp)
            guard hypot(velocity.x, velocity.y) > 15 else { stopInertia(); return }
            send?(.scroll(velocity.x * dt, velocity.y * dt))
            let decay = exp(-8 * dt)
            velocity.x *= decay; velocity.y *= decay
        }
        func stopInertia() { inertia?.invalidate(); inertia = nil }
    }
}

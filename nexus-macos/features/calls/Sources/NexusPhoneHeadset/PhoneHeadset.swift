import AppKit
import Combine
import CoreBluetooth
import Foundation
@preconcurrency import HeadsetWire
import SwiftUI

/// Keeps the newline-delimited JSON state from the helper process.
private final class HeadsetLineBuffer {
    private var data = Data()

    func append(_ chunk: Data) -> [Data] {
        data.append(chunk)
        var lines: [Data] = []
        while let newline = data.firstIndex(of: 10) {
            let line = data[data.startIndex..<newline]
            if !line.isEmpty { lines.append(Data(line)) }
            data.removeSubrange(data.startIndex...newline)
        }
        return lines
    }
}

/// Triggers the system Bluetooth prompt before the helper process uses IOBluetooth.
private final class BluetoothPermissionProbe: NSObject, CBCentralManagerDelegate {
    private var manager: CBCentralManager?
    private var completion: ((Bool) -> Void)?

    func request(_ completion: @escaping (Bool) -> Void) {
        if CBManager.authorization != .notDetermined {
            completion(CBManager.authorization == .allowedAlways)
            return
        }
        self.completion = completion
        manager = CBCentralManager(delegate: self, queue: .main)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard CBManager.authorization != .notDetermined else { return }
        let allowed = CBManager.authorization == .allowedAlways
        let finish = completion
        completion = nil
        manager = nil
        finish?(allowed)
    }
}

/// App-side owner of the bundled `NexusHeadset` helper. The helper is spawned only while the
/// setting is enabled and the app is running; closing its stdin asks it to return call audio to the phone.
@MainActor
public final class PhoneHeadsetManager: NSObject, ObservableObject {
    public static let shared = PhoneHeadsetManager()
    public static let enabledKey = "Nexus.phoneHeadsetEnabled"
    public static let phoneKey = "Nexus.phoneHeadsetPhone"
    public static let showCallWindowKey = "showCallWindow"

    @Published public private(set) var state = HeadsetState()
    @Published public private(set) var error: String?
    @Published public private(set) var running = false
    @Published public var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: Self.enabledKey)
            if enabled {
                start()
            } else {
                stop()
            }
        }
    }
    @Published public var selectedPhone: String? {
        didSet {
            guard selectedPhone != oldValue else { return }
            defaults.set(selectedPhone, forKey: Self.phoneKey)
            if enabled, running, let selectedPhone, !selectedPhone.isEmpty {
                requestedConnection = true
                send(.connect(selectedPhone))
            } else if enabled, running {
                send(.refresh)
            }
        }
    }

    /// Called after every state update so the Calls UI can mirror a headset call if needed.
    public var onState: ((HeadsetState) -> Void)?

    private let defaults: UserDefaults
    private let helperURL: URL?
    private let permissionProbe = BluetoothPermissionProbe()
    private var process: Process?
    private var input: FileHandle?
    private var token = UUID()
    private var stopping = false
    private var requestedConnection = false
    private var panel: NSPanel?
    private var panelCaller = ""
    private var terminateToken: NSObjectProtocol?

    public override convenience init() {
        self.init(helperURL: nil, defaults: .standard)
    }

    init(helperURL: URL?, defaults: UserDefaults) {
        self.helperURL = helperURL
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? false
        selectedPhone = defaults.string(forKey: Self.phoneKey)
        super.init()
        terminateToken = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    deinit {
        if let terminateToken { NotificationCenter.default.removeObserver(terminateToken) }
    }

    /// The helper is only ever launched while the setting is on.
    public func startIfEnabled() {
        guard enabled else { return }
        start()
    }

    public func start() {
        guard enabled else { return }
        guard process == nil else { return }
        guard let helper = helperURL ?? bundledHelper() else {
            error = String(localized: "The bundled phone headset helper is missing. Rebuild Nexus.")
            return
        }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            error = String(localized: "The bundled phone headset helper is missing. Rebuild Nexus.")
            return
        }
        switch CBManager.authorization {
        case .denied, .restricted:
            error = String(localized: "Allow Nexus to use Bluetooth in System Settings, Privacy & Security, Bluetooth.")
            return
        case .notDetermined:
            permissionProbe.request { [weak self] allowed in
                Task { @MainActor in
                    guard let self else { return }
                    guard self.enabled, self.process == nil else { return }
                    if allowed {
                        self.launch(helper)
                    } else {
                        self.error = String(localized: "Allow Nexus to use Bluetooth in System Settings, Privacy & Security, Bluetooth.")
                    }
                }
            }
            return
        default:
            launch(helper)
        }
    }

    private func bundledHelper() -> URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NexusHeadset")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    private func launch(_ helper: URL) {
        let process = Process()
        process.executableURL = helper
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = input
        let token = UUID()
        self.token = token
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor [weak self] in self?.ended(finished, token: token) }
        }

        let buffer = HeadsetLineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                Task { @MainActor [weak self] in
                    guard let self, self.token == token, self.running else { return }
                    self.error = String(localized: "The phone headset helper stopped.")
                }
                return
            }
            for line in buffer.append(chunk) {
                guard let state = try? JSONDecoder().decode(HeadsetState.self, from: line) else { continue }
                Task { @MainActor [weak self] in
                    guard let self, self.token == token else { return }
                    self.ingest(state)
                }
            }
        }

        do {
            try process.run()
        } catch {
            self.error = String(localized: "Could not start the phone headset helper.")
            return
        }
        self.process = process
        self.input = input.fileHandleForWriting
        running = true
        error = nil
        requestedConnection = false
        send(.refresh)
    }

    private func ended(_ finished: Process, token: UUID) {
        guard self.token == token, process === finished else { return }
        process = nil
        input = nil
        running = false
        closePanel()
        state = HeadsetState(phones: state.phones)
        if enabled, !stopping, error == nil {
            error = String(localized: "The phone headset helper stopped.")
        }
        stopping = false
    }

    /// Stops the helper. Closing stdin makes it disconnect and hand an active call back to the phone.
    public func stop() {
        stopping = true
        token = UUID()
        let process = self.process
        let input = self.input
        self.process = nil
        self.input = nil
        running = false
        closePanel()
        state = HeadsetState(phones: state.phones)
        requestedConnection = false
        if let process {
            process.terminationHandler = nil
            input?.closeFile()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { process.terminate() }
            }
        } else {
            input?.closeFile()
        }
        stopping = false
    }

    public func refresh() {
        guard enabled, running else { return }
        if state.link == .failed, let selectedPhone, !selectedPhone.isEmpty {
            requestedConnection = true
            send(.connect(selectedPhone))
        } else {
            send(.refresh)
        }
    }

    public func select(_ phone: String?) {
        selectedPhone = phone
    }

    public func answer() { send(.answer) }
    public func decline() { send(.end) }
    public func end() { send(.end) }
    public func hold() { send(.hold) }
    public func routeToMac() { send(.routeToMac) }
    public func mute(_ muted: Bool) { send(.mute(muted)) }
    public func tone(_ digit: String) { send(.tone(digit)) }

    private func send(_ command: HeadsetCommand) {
        guard let input, let data = try? JSONEncoder().encode(command) else { return }
        var line = data
        line.append(10)
        do {
            try input.write(contentsOf: line)
        } catch {
            self.error = String(localized: "The phone headset helper stopped.")
        }
    }

    private func ingest(_ next: HeadsetState) {
        let previous = state
        state = next
        error = nil
        onState?(next)

        if !next.phones.contains(where: { $0.id == selectedPhone }) {
            if selectedPhone == nil, let first = next.phones.first {
                selectedPhone = first.id
            }
        }
        if !requestedConnection, next.link == .idle, let id = selectedPhone, next.phones.contains(where: { $0.id == id }) {
            requestedConnection = true
            send(.connect(id))
        }
        if previous.link == .connected, next.link != .connected, previous.call != .idle, next.call == .idle {
            error = String(localized: "The headset connection was lost. The call stays on the phone.")
        }
        if next.link == .connected, previous.link != .connected {
            requestedConnection = true
        }
        if next.call == .idle {
            closePanel()
        } else {
            updatePanel(next, previous: previous)
        }
    }

    private var showsCallWindow: Bool {
        defaults.object(forKey: Self.showCallWindowKey) as? Bool ?? true
    }

    private func updatePanel(_ next: HeadsetState, previous: HeadsetState) {
        if next.call == .incoming, previous.call != .incoming, showsCallWindow {
            showPanel(for: next)
        }
        guard let panel, panel.isVisible else { return }
        if next.caller != panelCaller {
            panelCaller = next.caller
            panel.title = next.caller.isEmpty ? String(localized: "Incoming call") : next.caller
        }
        if next.call == .incoming { panel.orderFrontRegardless() }
    }

    private func showPanel(for state: HeadsetState) {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 190),
                styleMask: [.titled, .closable, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: PhoneHeadsetCallView(model: self).padding().frame(width: 340))
            panel.center()
            self.panel = panel
        }
        panelCaller = state.caller
        panel?.title = state.caller.isEmpty ? String(localized: "Incoming call") : state.caller
        panel?.orderFrontRegardless()
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

/// Starts the assistant at launch, including a launch at login where no Calls view was drawn yet.
@_cdecl("NexusStartPhoneHeadset")
public func NexusStartPhoneHeadset() {
    Task { @MainActor in
        PhoneHeadsetManager.shared.startIfEnabled()
    }
}

/// Phone › Calls & Messages: enable the computer as a phone headset, choose a paired phone, see status and call controls.
public struct PhoneHeadsetView: View {
    @ObservedObject var model: PhoneHeadsetManager
    @AppStorage(PhoneHeadsetManager.showCallWindowKey) private var showCallWindow = true

    public init(model: PhoneHeadsetManager) {
        self.model = model
    }

    private var status: LocalizedStringKey {
        switch model.state.link {
        case .idle: "Not connected"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .failed: "Connection failed"
        }
    }

    private var callState: LocalizedStringKey {
        switch model.state.call {
        case .idle: "No call"
        case .incoming: "Incoming call"
        case .outgoing: "Calling…"
        case .active: "Call active"
        case .held: "Call on hold"
        }
    }

    public var body: some View {
        Section("Phone headset") {
            Toggle("Use this computer as phone headset", isOn: $model.enabled)
            Text("When on, Nexus connects to the chosen paired phone as a Bluetooth hands-free headset. When off, the helper does not run and calls stay on the phone.")
                .foregroundStyle(.secondary)
            if model.enabled {
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.state.link == .connected ? Color.green : model.state.link == .connecting ? Color.orange : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(status)
                    Spacer()
                    Button("Refresh", action: model.refresh)
                }
                if model.state.phones.isEmpty {
                    Text("Pair your phone with this Mac in Bluetooth settings first.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Phone", selection: Binding(get: { model.selectedPhone }, set: { model.select($0) })) {
                        Text("Choose a phone").tag(Optional<String>.none)
                        ForEach(model.state.phones) { phone in
                            Text(phone.name).tag(Optional(phone.id))
                        }
                    }
                    .disabled(model.state.call != .idle)
                }
                if model.state.call != .idle || model.state.audio || model.state.audioFailed {
                    HStack {
                        Text(callState)
                        if !model.state.caller.isEmpty {
                            Text(verbatim: "· \(model.state.caller)")
                        }
                        Spacer()
                        if model.state.audio {
                            Text("Sound on this computer")
                                .foregroundStyle(.green)
                        } else {
                            Text("Sound on the phone")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if model.state.call == .incoming {
                        HStack {
                            Button("Accept", action: model.answer)
                                .keyboardShortcut(.defaultAction)
                            Button("Decline", action: model.decline)
                        }
                    } else if model.state.call != .idle {
                        HStack {
                            Button("End", action: model.end)
                            if model.state.audio {
                                Button(model.state.muted ? "Unmute" : "Mute") {
                                    model.mute(!model.state.muted)
                                }
                            }
                            if model.state.canHold {
                                Button(model.state.call == .held ? "Resume" : "Hold", action: model.hold)
                            }
                            if !model.state.audio, model.state.call == .active {
                                Button("Use this computer for sound", action: model.routeToMac)
                            }
                        }
                    }
                }
                if model.state.audioFailed || (model.state.link == .connected && model.state.call != .idle && !model.state.audio) {
                    Text("Call sound stays on the phone until it is routed to this computer.")
                        .foregroundStyle(.orange)
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            Toggle("Show call window when a call arrives", isOn: $showCallWindow)
        }
        .onAppear { model.startIfEnabled() }
    }
}

/// The small floating window for a headset call, with the same Accept/End controls as the Calls page.
public struct PhoneHeadsetCallView: View {
    @ObservedObject var model: PhoneHeadsetManager

    public init(model: PhoneHeadsetManager) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.state.caller.isEmpty ? "Unknown caller" : model.state.caller)
                .font(.headline)
                .lineLimit(1)
            Text(model.state.call == .incoming ? "Incoming call" : model.state.call == .held ? "Call on hold" : "Call active")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(model.state.audio ? "Sound on this computer" : "Sound on the phone")
                .font(.caption)
                .foregroundStyle(model.state.audio ? .green : .secondary)
            Spacer(minLength: 0)
            if model.state.call == .incoming {
                HStack {
                    Button("Accept", action: model.answer)
                        .buttonStyle(.borderedProminent)
                    Button("Decline", action: model.decline)
                }
            } else {
                HStack {
                    Button("End", action: model.end)
                    if model.state.audio {
                        Button(model.state.muted ? "Unmute" : "Mute") {
                            model.mute(!model.state.muted)
                        }
                    }
                    if model.state.canHold {
                        Button(model.state.call == .held ? "Resume" : "Hold", action: model.hold)
                    }
                }
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

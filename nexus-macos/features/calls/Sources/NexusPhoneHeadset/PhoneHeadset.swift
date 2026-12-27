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

/// Borderless call card: it can take key focus for its buttons without activating Nexus.
private final class HeadsetCallPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// App-side owner of the bundled `NexusHeadset` helper. The helper is spawned only while the
/// setting is enabled and the app is running; closing its stdin ends the headset connection and
/// leaves an active call on the phone.
@MainActor
public final class PhoneHeadsetManager: NSObject, ObservableObject {
    public static let shared = PhoneHeadsetManager()
    public static let enabledKey = "Nexus.phoneHeadsetEnabled"
    public static let phoneKey = "Nexus.phoneHeadsetPhone"
    public static let showCallWindowKey = "showCallWindow"

    @Published public private(set) var state = HeadsetState()
    @Published public private(set) var error: String?
    @Published public private(set) var running = false
    /// The contact name matching the current caller number, when the phone shared contacts.
    @Published public private(set) var callerName: String?

    /// Looks up a contact name for a caller number. Set by FeatureHub from the phone's contacts.
    public var contactName: (@MainActor (String) -> String?)? {
        didSet { refreshCaller() }
    }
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
    private var panelCallKey = ""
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

    /// Stops the helper. Closing stdin ends the headset connection and leaves an active call on the phone.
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
    public func mute(_ muted: Bool) { send(.mute(muted)) }
    public func tone(_ digit: String) { send(.tone(digit)) }

    /// A caller as sent by the phone plus the name matched from the phone's own call data.
    nonisolated public static func callerDisplay(caller: String, callerNumber: String = "", contactName: String?) -> (title: String, subtitle: String?) {
        let raw = caller.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = callerNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = contactName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty && name.caseInsensitiveCompare(number) != .orderedSame {
            if !number.isEmpty { return (name, number) }
            if !raw.isEmpty && raw.caseInsensitiveCompare(name) != .orderedSame { return (name, raw) }
            return (name, nil)
        }
        if !raw.isEmpty {
            let subtitle = (!number.isEmpty && number.caseInsensitiveCompare(raw) != .orderedSame) ? number : nil
            return (raw, subtitle)
        }
        if !number.isEmpty { return (number, nil) }
        return ("", nil)
    }

    /// The compact caller label for the settings row.
    nonisolated public static func callerText(caller: String, callerNumber: String = "", contactName: String?) -> String {
        let display = callerDisplay(caller: caller, callerNumber: callerNumber, contactName: contactName)
        if let subtitle = display.subtitle, !display.title.isEmpty {
            return "\(display.title) · \(subtitle)"
        }
        return display.title
    }

    /// Re-checks the current caller against the phone's data. Called when a call changes or calls/contacts update.
    public func refreshCaller() {
        let raw = state.caller.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = state.callerNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let lookup = number.isEmpty ? raw : number
        let name = lookup.isEmpty ? nil : contactName?(lookup)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (name?.isEmpty == false) ? name : nil
        guard next != callerName else { return }
        callerName = next
        if let panel, panel.isVisible {
            panel.title = panelTitle
            let key = panelKey(state)
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let self, let panel, panel.isVisible else { return }
                self.updatePanelSize(panel, callKey: key)
            }
        }
    }

    private var panelTitle: String {
        let display = Self.callerDisplay(caller: state.caller, callerNumber: state.callerNumber, contactName: callerName)
        return display.title.isEmpty ? String(localized: "Incoming call") : display.title
    }

    private func panelKey(_ state: HeadsetState) -> String {
        "\(state.call)|\(state.audio)|\(state.audioFailed)|\(state.canHold)|\(state.muted)|\(state.caller)|\(state.callerNumber)|\(callerName ?? "")|\(state.link)"
    }

    /// Hides the incoming-call card without ending the call; the call itself goes on.
    public func dismissCallWindow() {
        panel?.orderOut(nil)
    }

    /// The right-center origin for a call panel of `size` on the active screen.
    static func callPanelOrigin(for size: NSSize, in visible: NSRect) -> NSPoint {
        NSPoint(
            x: max(visible.minX, visible.maxX - size.width),
            y: max(visible.minY, visible.minY + (visible.height - size.height) / 2)
        )
    }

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
        refreshCaller()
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
            callerName = nil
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
            panel.title = panelTitle
        }
        let key = panelKey(next)
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel.isVisible else { return }
            self.updatePanelSize(panel, callKey: key)
        }
        if next.call == .incoming { panel.orderFrontRegardless() }
    }

    private func showPanel(for state: HeadsetState) {
        if panel == nil {
            let panel = HeadsetCallPanel(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.isMovableByWindowBackground = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isFloatingPanel = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let hosting = NSHostingView(rootView: PhoneHeadsetCallView(model: self).frame(width: 420))
            hosting.autoresizingMask = [.width]
            panel.contentView = hosting
            self.panel = panel
        }
        panelCaller = state.caller
        panelCallKey = ""
        panel?.title = panelTitle
        if let panel {
            updatePanelSize(panel, callKey: panelKey(state), forcePlace: true)
            panel.orderFrontRegardless()
        }
    }

    private func updatePanelSize(_ panel: NSPanel, callKey: String, forcePlace: Bool = false) {
        guard forcePlace || callKey != panelCallKey else { return }
        panelCallKey = callKey
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard size.width > 1, size.height > 1 else { return }
        let changed = abs(panel.frame.width - size.width) > 1 || abs(panel.frame.height - size.height) > 1
        if changed {
            panel.setContentSize(size)
        }
        if forcePlace || changed {
            let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            panel.setFrameOrigin(Self.callPanelOrigin(for: panel.frame.size, in: visible))
        }
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        panelCaller = ""
        panelCallKey = ""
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

    private var caller: String {
        PhoneHeadsetManager.callerText(caller: model.state.caller, callerNumber: model.state.callerNumber, contactName: model.callerName)
    }

    public var body: some View {
        Section {
            Toggle("Use this computer as phone headset", isOn: $model.enabled)
            Text("When on, Nexus connects to the chosen paired phone as a Bluetooth hands-free headset. When off, the helper does not run and calls stay on the phone.")
                .foregroundStyle(.secondary)
            Text("On this Mac, call sound stays on the phone. Calls can still be answered, ended, held, and controlled here.")
                .foregroundStyle(.secondary)
            if model.enabled {
                HStack(spacing: 10) {
                    Circle()
                        .fill(model.state.link == .connected ? Color.green
                              : model.state.link == .connecting ? Color.orange
                              : model.state.link == .failed ? Color.red
                              : Color.secondary)
                        .frame(width: 10, height: 10)
                    Text(status)
                        .fontWeight(.semibold)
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
                if model.state.call != .idle || model.state.audio {
                    HStack {
                        Text(callState)
                        if !caller.isEmpty {
                            Text(verbatim: "· \(caller)")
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

                        }
                    }
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            Toggle("Show call window when a call arrives", isOn: $showCallWindow)
        } header: {
            Text("Phone headset")
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .onAppear { model.startIfEnabled() }
    }
}

/// The floating card for a headset call, with the same Accept/End controls as the Calls page.
public struct PhoneHeadsetCallView: View {
    @ObservedObject var model: PhoneHeadsetManager

    public init(model: PhoneHeadsetManager) {
        self.model = model
    }

    private var callState: LocalizedStringKey {
        switch model.state.call {
        case .incoming: "Incoming call"
        case .outgoing: "Calling…"
        case .active: "Call active"
        case .held: "Call on hold"
        case .idle: "No call"
        }
    }

    private var isIncoming: Bool { model.state.call == .incoming }

    private var caller: (title: String, subtitle: String?) {
        PhoneHeadsetManager.callerDisplay(caller: model.state.caller, callerNumber: model.state.callerNumber, contactName: model.callerName)
    }

    private var tint: Color {
        if isIncoming { return .green }
        if model.state.call == .held { return .orange }
        return model.state.audio ? .green : .accentColor
    }

    private var symbol: String {
        if isIncoming { return "phone.arrow.down.left.fill" }
        if model.state.call == .held { return "pause.fill" }
        return "phone.fill"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: caller.title.isEmpty ? String(localized: "Unknown caller") : caller.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    if let subtitle = caller.subtitle {
                        Text(verbatim: subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(callState)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    model.dismissCallWindow()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Close")
            }
            HStack(spacing: 6) {
                Image(systemName: model.state.audio ? "speaker.wave.2.fill" : "iphone")
                Text(model.state.audio ? "Sound on this computer" : "Sound on the phone")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(model.state.audio ? Color.green : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background((model.state.audio ? Color.green : Color.secondary).opacity(0.12), in: Capsule())
            if let error = model.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if isIncoming {
                HStack(spacing: 10) {
                    Button {
                        model.decline()
                    } label: {
                        Label("Decline", systemImage: "phone.down.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    Button {
                        model.answer()
                    } label: {
                        Label("Accept", systemImage: "phone.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.large)
                }
            } else if model.state.call != .idle {
                HStack(spacing: 8) {
                    Button {
                        model.end()
                    } label: {
                        Label("End", systemImage: "phone.down.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    if model.state.audio {
                        Button {
                            model.mute(!model.state.muted)
                        } label: {
                            Label(model.state.muted ? "Unmute" : "Mute",
                                  systemImage: model.state.muted ? "mic.slash.fill" : "mic.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                    if model.state.canHold {
                        Button {
                            model.hold()
                        } label: {
                            Label(model.state.call == .held ? "Resume" : "Hold",
                                  systemImage: model.state.call == .held ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 10)
        .padding(20)
    }
}

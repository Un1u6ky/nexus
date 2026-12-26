import AppIntents
import Combine
import CryptoKit
import Foundation
import Intents
import UIKit

struct QuietState: Codable, Equatable {
    var feature = FeatureName.quietMode
    var kind = "state"
    let on: Bool
    let since: UInt64

    func takes(_ incoming: QuietState) -> Bool {
        incoming.kind == "state" && incoming.feature == feature && (incoming.since > since || (incoming.since == since && incoming.on && !on))
    }
}

/// A separate encrypted message in the fixed-size BLE write also used for Find.
enum DesktopQuietPacket {
    static let marker = Data("NXQ1".utf8)
    static let context = Data("NEXUS-BLE-DESKTOP-QUIET-1".utf8)
    static let toDesktop = Data("NEXUS-BLE-IOS-TO-DESKTOP-QUIET-1".utf8)

    static func seal(_ state: QuietState, presence: UUID, now: UInt64, key: Data,
                     nonce: AES.GCM.Nonce = AES.GCM.Nonce()) -> Data? {
        guard key.count == 32 else { return nil }
        let header = marker + withUnsafeBytes(of: presence.uuid) { Data($0) }
        var body = withUnsafeBytes(of: now.bigEndian) { Data($0) }
        body.append(state.on ? 1 : 0)
        withUnsafeBytes(of: state.since.bigEndian) { body.append(contentsOf: $0) }
        body.append(Data(count: 90))
        guard let box = try? AES.GCM.seal(body, using: SymmetricKey(data: key), nonce: nonce,
                                          authenticating: header).combined else { return nil }
        return header + box
    }

    static func open(_ packet: Data, now: UInt64, key: (UUID, Data) -> Data?) -> (UUID, QuietState)? {
        guard packet.count == 155, packet.starts(with: marker) else { return nil }
        let sender = UUID(uuid: packet.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: uuid_t.self) })
        guard let secret = key(sender, context), secret.count == 32,
              let box = try? AES.GCM.SealedBox(combined: packet.dropFirst(20)),
              let body = try? AES.GCM.open(box, using: SymmetricKey(data: secret), authenticating: packet.prefix(20)),
              body.count == 107, body[8] <= 1 else { return nil }
        let sent = body.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard max(now, sent) - min(now, sent) <= 60 else { return nil }
        let since = body.dropFirst(9).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return (sender, QuietState(on: body[8] == 1, since: since))
    }
}

enum FocusCommand {
    static func name(_ on: Bool) -> String { on ? "Nexus Focus On" : "Nexus Focus Off" }

    static func importURL(_ on: Bool) -> URL? {
        Bundle.main.url(forResource: name(on), withExtension: "shortcut")
    }

    static func runURL(_ on: Bool, token: UUID) -> URL? {
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "x-callback-url"
        components.path = "/run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: name(on))] +
            ["success", "error", "cancel"].map {
                URLQueryItem(name: "x-\($0)", value: "nexus-focus://\($0)/\(token.uuidString)")
            }
        return components.url
    }
}

/// The user attaches this filter to Do Not Disturb in iOS Settings.
struct NexusFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Share Focus status with Nexus"
    // iOS can return an empty configuration when no filter is active.
    @Parameter(title: "Share Do Not Disturb")
    var share: Bool?

    var displayRepresentation: DisplayRepresentation { .init(title: "Share Focus status with Nexus") }

    @MainActor
    func perform() async throws -> some IntentResult {
        await QuietMode.live?.refreshFilter()
        return .result()
    }
}

struct RefreshFocusIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Focus status in Nexus"

    @MainActor
    func perform() async throws -> some IntentResult {
        await QuietMode.live?.refreshFilter()
        return .result()
    }
}

enum FocusChange: String, AppEnum {
    case turnOn, turnOff, unchanged

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Do Not Disturb request"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .turnOn: "Turn on Do Not Disturb",
        .turnOff: "Turn off Do Not Disturb",
        .unchanged: "No change"
    ]
}

/// Shortcuts runs Set Focus itself, without a URL round trip through the foreground app.
struct TakeFocusChangeIntent: AppIntent {
    static var title: LocalizedStringResource = "Take pending Do Not Disturb request"
    static var description = IntentDescription("Takes the latest request once. Use If and Set Focus to apply it. Leave No change empty.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<FocusChange> {
        .result(value: QuietMode.live?.takeForAutomation() ?? .unchanged)
    }
}

@MainActor
final class QuietMode: ObservableObject {
    static weak var live: QuietMode?
    @Published var automatic: Bool {
        didSet { defaults.set(automatic, forKey: "Nexus.autoFocus") }
    }
    @Published private(set) var launchFailed = false
    @Published private(set) var importFailed = false
    // Shortcuts does not expose its library or confirm that an import was accepted.
    @Published private var confirmedShortcuts: Set<Bool> {
        didSet { defaults.set(Array(confirmedShortcuts), forKey: Self.confirmedShortcutsKey) }
    }
    var unconfirmedShortcuts: [Bool] { [true, false].filter { !confirmedShortcuts.contains($0) } }
    @Published var bluetoothConnected = false
    var onEnabled: ((Bool) -> Void)?
    private var running: (token: UUID, on: Bool)?
    private var returnedAt: TimeInterval?
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    // Focus status is a privacy-filtered signal. It can remain false after a successful On.
    // Remember the need for an explicit Off without publishing an unobserved state.
    private var needsOff: Bool {
        get { defaults.bool(forKey: "Nexus.focusNeedsOff") }
        set { defaults.set(newValue, forKey: "Nexus.focusNeedsOff") }
    }
    var notify: ((QuietState?) -> Void)?
    var isTrusted: (UUID) -> Bool = { _ in false }
    private struct SavedRequest: Codable {
        let state: QuietState
        let peer: UUID
    }
    private static let requestKey = "Nexus.pendingFocusRequest"
    private static let confirmedShortcutsKey = "Nexus.confirmedFocusShortcuts"
    private var attempted: QuietState?
    private var handedOff: QuietState?
    private var tapped: QuietState?
    @Published private(set) var enabled: Bool
    @Published private(set) var current: Bool?
    var statusUnconfirmed: Bool { needsOff && current == false }
    @Published private(set) var pending: QuietState? {
        didSet {
            if pending == nil { defaults.removeObject(forKey: Self.requestKey) }
            tapped = nil
            attempted = nil
            launchFailed = false
            notify?(pending)
        }
    }
    var send: ((String, UUID) -> Void)?
    var sendBluetooth: ((QuietState) -> Void)?
    var bluetoothState: QuietState? {
        guard enabled, let state, current == state.on, !statusUnconfirmed else { return nil }
        return state
    }
    private var filterActive = false
    private var filterRead = 0
    var peers: () -> [UUID] = { [] }
    private var state: QuietState?
    private var timer: Timer?
    private var announced = false
    private let defaults: UserDefaults
    private let readStatus: () -> Bool?
    typealias OpenShortcut = @MainActor (URL, @escaping @MainActor @Sendable (Bool) -> Void) -> Void
    private let open: OpenShortcut

    init(defaults: UserDefaults = .standard, readStatus: @escaping () -> Bool? = {
        let center = INFocusStatusCenter.default
        return center.authorizationStatus == .authorized ? center.focusStatus.isFocused : nil
    }, open: @escaping OpenShortcut = { url, completion in
        UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }) {
        self.defaults = defaults
        self.readStatus = readStatus
        self.open = open
        enabled = defaults.bool(forKey: "Nexus.shareQuiet")
        automatic = defaults.bool(forKey: "Nexus.autoFocus")
        confirmedShortcuts = Set(defaults.array(forKey: Self.confirmedShortcutsKey) as? [Bool] ?? [])
        if let data = defaults.data(forKey: "Nexus.quietState") {
            state = try? JSONDecoder().decode(QuietState.self, from: data)
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshFilter()
                if self?.pending != nil && UIApplication.shared.applicationState == .active {
                    self?.applyIfActive()
                }
            }
        }
        Task { await refreshFilter() }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        defaults.set(on, forKey: "Nexus.shareQuiet")
        onEnabled?(on)
        announced = false
        if on {
            for id in peers() { request(id) }
            Task { await authorize() }
        } else {
            filterRead += 1
            filterActive = false
            automatic = false
            running = nil
            handedOff = nil
            needsOff = false
            pending = nil
            current = nil
        }
    }

    func authorize() async {
        _ = await INFocusStatusCenter.default.requestAuthorization()
        await refreshFilter()
    }

    func refreshFilter() async {
        guard enabled else { return }
        filterRead += 1
        let read = filterRead
        let active: Bool
        do {
            active = try await NexusFocusFilter.current.share == true
        } catch SetFocusFilterIntentError.notFound {
            active = false
        } catch {
            return refresh()
        }
        guard enabled, read == filterRead else { return }
        updateFilter(active)
    }

    func updateFilter(_ active: Bool) {
        guard enabled else { return }
        filterActive = active
        refresh()
    }

    func refresh() {
        guard enabled else { return }
        guard let observed = filterActive ? true : readStatus() else {
            current = nil
            return
        }
        current = observed
        if observed && needsOff { needsOff = false }
        if !observed && (needsOff || running?.on == true) { return }
        if let pending, pending.on == observed {
            self.pending = nil
            record(pending)
        } else if let handedOff, handedOff.on == observed, state?.takes(handedOff) ?? true {
            self.handedOff = nil
            record(handedOff)
        } else if state?.on != observed {
            if state != nil { self.pending = nil }
            record(QuietState(on: observed, since: state == nil && !filterActive ? 0 : nextTimestamp()))
        } else if !announced, let state {
            record(state)
        }
    }

    func receive(_ json: String, from id: UUID) {
        guard enabled else { return }
        refresh()
        if FeatureWire.envelope(json)?.kind == "state-request" { greet(id); return }
        guard let incoming = FeatureWire.decode(QuietState.self, json), incoming.kind == "state",
              incoming.feature == FeatureName.quietMode else { return }
        if let state, !state.takes(incoming) { return }
        if let pending, !pending.takes(incoming) { return }
        if let handedOff, !handedOff.takes(incoming) { return }
        handedOff = nil
        let matches = incoming.on ? (current == true || needsOff) : (current == false && !needsOff && running?.on != true)
        if matches {
            pending = nil
            record(incoming)
            return
        }
        defaults.set(try? JSONEncoder().encode(SavedRequest(state: incoming, peer: id)), forKey: Self.requestKey)
        pending = incoming
        applyIfActive()
    }

    func takeForAutomation() -> FocusChange {
        guard enabled, running == nil else { return .unchanged }
        refresh()
        guard let pending else { return .unchanged }
        handedOff = pending
        self.pending = nil
        // The workflow is responsible for Set Focus. Keep the opposite request
        // actionable even if the shared Focus status never changes.
        needsOff = pending.on
        return pending.on ? .turnOn : .turnOff
    }

    func openRequest(since: UInt64, on: Bool) {
        let request = QuietState(on: on, since: since)
        guard enabled, let data = defaults.data(forKey: Self.requestKey),
              let saved = try? JSONDecoder().decode(SavedRequest.self, from: data),
              saved.state == request, isTrusted(saved.peer), state?.takes(request) ?? true else { return }
        if pending == nil { pending = request }
        guard pending == request, attempted != pending || launchFailed else { return }
        tapped = pending
        applyIfActive()
    }

    func applyIfActive() {
        guard enabled, UIApplication.shared.applicationState == .active else { return }
        refresh()
        guard let pending, tapped == pending || (automatic && current != nil && attempted != pending) else { return }
        // Let iOS finish the previous app transition before opening Shortcuts again.
        if let returnedAt, uptime() - returnedAt < 0.8 { return }
        runShortcut(pending.on)
    }

    func importShortcut(_ on: Bool) {
        guard let file = FocusCommand.importURL(on) else {
            importFailed = true
            return
        }
        importFailed = false
        open(file) { [weak self] opened in
            self?.importFailed = !opened
        }
    }

    func confirmShortcuts() {
        importFailed = false
        confirmedShortcuts = [true, false]
    }

    func runShortcut(_ on: Bool) {
        let token = UUID()
        guard enabled, let url = FocusCommand.runURL(on, token: token) else { return }
        running = (token, on)
        let request = pending
        tapped = nil
        attempted = request
        launchFailed = false
        open(url) { [weak self] opened in
            if !opened, self?.running?.token == token {
                self?.running = nil
                self?.launchFailed = true
            }
        }
    }

    func returnedFromShortcut(_ url: URL) {
        guard url.scheme == "nexus-focus", let command = running,
              url.path == "/\(command.token.uuidString)", let result = url.host,
              ["success", "error", "cancel"].contains(result) else { return }
        running = nil
        returnedAt = uptime()
        if result == "success" {
            confirmedShortcuts.insert(command.on)
            needsOff = command.on && current != true
            if needsOff, let pending, pending.on {
                self.pending = nil
                // Preserve the request's timestamp across restarts without broadcasting
                // a change that the system hasn't reported.
                record(pending)
                announced = false
            }
        } else if result == "error" {
            confirmedShortcuts.remove(command.on)
        }
        refresh()
        launchFailed = result == "error"
    }

    func request(_ id: UUID) {
        guard enabled, let json = FeatureWire.encode(FeatureEnvelope(feature: FeatureName.quietMode, kind: "state-request", requestId: nil)) else { return }
        send?(json, id)
    }

    func greet(_ id: UUID) {
        guard enabled, let state, current == state.on, let json = FeatureWire.encode(state) else { return }
        send?(json, id)
    }

    private func nextTimestamp() -> UInt64 {
        let last = state?.since ?? 0
        return max(FeatureWire.now(), last == .max ? last : last + 1)
    }

    private func record(_ value: QuietState) {
        let shouldBroadcast = state != value || !announced
        state = value
        defaults.set(try? JSONEncoder().encode(value), forKey: "Nexus.quietState")
        announced = true
        if shouldBroadcast {
            for id in peers() { greet(id) }
            if let bluetoothState { sendBluetooth?(bluetoothState) }
        }
    }
}

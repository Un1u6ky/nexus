import Combine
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

/// iOS exposes the shared Focus status; changing Focus itself is a user action in Shortcuts.
@MainActor
final class QuietMode: ObservableObject {
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "Nexus.shareQuiet")
    @Published private(set) var current: Bool?
    @Published private(set) var pending: QuietState?
    var send: ((String, UUID) -> Void)?
    var peers: () -> [UUID] = { [] }
    private var state: QuietState?
    private var timer: Timer?
    private var announced = false
    private let defaults = UserDefaults.standard

    init() {
        if let data = defaults.data(forKey: "Nexus.quietState") {
            state = try? JSONDecoder().decode(QuietState.self, from: data)
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        defaults.set(on, forKey: "Nexus.shareQuiet")
        announced = false
        if on {
            for id in peers() { request(id) }
            Task { await authorize() }
        } else {
            pending = nil
            current = nil
        }
    }

    func authorize() async {
        _ = await INFocusStatusCenter.default.requestAuthorization()
        refresh()
    }

    func refresh() {
        guard enabled else { return }
        guard INFocusStatusCenter.default.authorizationStatus == .authorized,
              let observed = INFocusStatusCenter.default.focusStatus.isFocused else {
            current = nil
            return
        }
        current = observed
        if let pending, pending.on == observed {
            self.pending = nil
            record(pending)
        } else if state?.on != observed {
            if state != nil { self.pending = nil }
            record(QuietState(on: observed, since: state == nil ? 0 : nextTimestamp()))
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
        if let state, state.on == incoming.on, current == incoming.on {
            pending = nil
            if incoming.since > state.since { record(incoming) }
            return
        }
        pending = incoming
        refresh()
    }

    func applyPending() {
        guard let pending else { return }
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: pending.on ? "Nexus Focus On" : "Nexus Focus Off")]
        if let url = components.url { UIApplication.shared.open(url) }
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
        if shouldBroadcast { for id in peers() { greet(id) } }
    }
}

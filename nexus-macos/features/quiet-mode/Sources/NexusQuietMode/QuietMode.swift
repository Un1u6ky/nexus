import AppKit
import Combine
import Foundation
import NexusCore

public struct QuietState: Codable, Equatable {
    public var feature = FeatureName.quietMode
    public var kind = "state"
    public let on: Bool
    public let since: UInt64

    public init(on: Bool, since: UInt64) { self.on = on; self.since = since }

    public func takes(_ incoming: QuietState) -> Bool {
        incoming.kind == "state" && incoming.feature == feature && (incoming.since > since || (incoming.since == since && incoming.on && !on))
    }
}

/// The configured Shortcuts own access to the system Focus; Nexus never writes its private database.
@MainActor
public final class QuietMode: ObservableObject {
    @Published public private(set) var enabled = UserDefaults.standard.bool(forKey: "Nexus.shareQuiet")
    @Published public private(set) var current: Bool?
    @Published public private(set) var busy = false
    @Published public private(set) var applyFailed = false
    public enum SetupStatus: Equatable {
        case checking, missing, preparing, confirming, ready, failed
    }
    @Published public private(set) var setupStatus: SetupStatus = .checking
    public var send: ((String, UUID) -> Void)?
    public var peers: () -> [UUID] = { [] }
    private var state: QuietState?
    private var pending: QuietState?
    private var unconfirmed: QuietState?
    private var focusObservers: [NSObjectProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var revisionTimer: Timer?
    private var focusRevision: FocusFileRevision?
    private var refreshTask: Task<Void, Never>?
    private var refreshAfterCurrent = false
    private var setupTask: Task<Void, Never>?
    private var setupID = UUID()
    private let defaults = UserDefaults.standard

    public init() {
        if let data = defaults.data(forKey: "Nexus.quietState") {
            state = try? JSONDecoder().decode(QuietState.self, from: data)
        }
    }

    public func start() {
        guard focusObservers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for (name, active) in [
            ("_NSDoNotDisturbEnabledNotification", Optional(true)),
            ("_NSDoNotDisturbDisabledNotification", Optional(false)),
            ("com.apple.donotdisturb.state.changed", nil),
        ] {
            focusObservers.append(center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.focusChanged(active) }
            })
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.focusChanged(nil) }
        }
        // Some macOS releases do not deliver distributed Focus notifications. Checking only the
        // file revision is silent and avoids starting Shortcuts when Focus has not changed.
        revisionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkFocusRevision() }
        }
        if enabled { checkSetup() }
    }

    public func setupShortcuts() {
        checkSetup()
    }

    private func checkSetup() {
        guard enabled, setupTask == nil else { return }
        setupStatus = .checking
        let id = UUID()
        setupID = id
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.setupID == id { self.setupTask = nil } }
            let available = await ShortcutsTool.available()
            guard self.enabled, !Task.isCancelled else { return }
            guard let existing = available else { self.setupStatus = .failed; return }
            // Focus Status reports whether notification silencing is shared with this app. It can
            // be false even while a system Focus is active. Always query the actual Focus instead.
            let missing = FocusShortcut.allCases.filter { !existing.contains($0.rawValue) }
            if !missing.isEmpty {
                guard await self.install(missing) else { return }
            }
            guard self.enabled, !Task.isCancelled else { return }
            self.setupStatus = .ready
            self.focusRevision = FocusFileRevision.read()
            self.applyFailed = false
            for id in self.peers() { self.request(id) }
            self.refresh()
        }
    }

    private func install(_ shortcuts: [FocusShortcut]) async -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { setupStatus = .failed; return false }
        defer { try? FileManager.default.removeItem(at: directory) }
        for shortcut in shortcuts {
            guard enabled, !Task.isCancelled else { return false }
            setupStatus = .preparing
            let prepared = await ShortcutsTool.prepare(shortcut, directory: directory)
            guard enabled, !Task.isCancelled else { return false }
            guard let file = prepared else { setupStatus = .failed; return false }
            // The system imports a signed file only after the user's confirmation in Shortcuts.
            guard NSWorkspace.shared.open(file) else { setupStatus = .failed; return false }
            setupStatus = .confirming
            let deadline = Date().addingTimeInterval(90)
            var installed = false
            while enabled && !Task.isCancelled && Date() < deadline {
                if await ShortcutsTool.available()?.contains(shortcut.rawValue) == true {
                    installed = true
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard enabled, !Task.isCancelled else { return false }
            guard installed else { setupStatus = .missing; return false }
        }
        return true
    }

    public func setEnabled(_ on: Bool) {
        enabled = on
        defaults.set(on, forKey: "Nexus.shareQuiet")
        didAnnounce = false
        applyFailed = false
        if on {
            checkSetup()
        } else {
            setupTask?.cancel()
            setupTask = nil
            setupID = UUID()
            setupStatus = .checking
            refreshTask?.cancel()
            refreshTask = nil
            refreshAfterCurrent = false
            focusRevision = nil
            pending = nil
            unconfirmed = nil
            current = nil
        }
    }

    public func request(_ id: UUID) {
        guard enabled, let json = FeatureWire.encode(FeatureEnvelope(feature: FeatureName.quietMode, kind: "state-request", requestId: nil)) else { return }
        send?(json, id)
    }

    public func greet(_ id: UUID) {
        guard enabled, let state, current == state.on, let json = FeatureWire.encode(state) else { return }
        send?(json, id)
    }

    public func receive(_ json: String, from id: UUID) {
        guard enabled else { return }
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
        unconfirmed = nil
        refresh()
    }

    public func setLocal(_ on: Bool) {
        guard enabled else { return }
        pending = QuietState(on: on, since: nextTimestamp())
        unconfirmed = nil
        refresh()
    }

    private func checkFocusRevision() {
        guard enabled, setupStatus == .ready, !busy else { return }
        let revision = FocusFileRevision.read()
        guard revision != focusRevision else { return }
        focusRevision = revision
        focusChanged(nil)
    }

    private func readStatus() async -> Bool? {
        // Sample before reading so a change during the command is still visible on the next tick.
        focusRevision = FocusFileRevision.read()
        return await ShortcutsTool.readStatus()
    }

    private func focusChanged(_ active: Bool?) {
        guard enabled, setupStatus == .ready else { return }
        if let active, current == active, !busy { return }
        if busy {
            refreshAfterCurrent = true
            return
        }
        // macOS may emit multiple notifications for the same change; read Focus once.
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.refreshTask = nil
            self.refresh()
        }
    }

    public func refresh() {
        guard enabled, setupStatus == .ready else { return }
        if busy {
            refreshAfterCurrent = true
            return
        }
        refreshTask?.cancel()
        refreshTask = nil
        refreshAfterCurrent = false
        busy = true
        let id = setupID
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.busy = false
                if self.refreshAfterCurrent {
                    self.refreshAfterCurrent = false
                    self.focusChanged(nil)
                }
            }
            let observed = await self.readStatus()
            guard self.enabled, self.setupID == id else { return }
            self.current = observed
            guard let observed else { return }
            if let unconfirmed = self.unconfirmed, observed == unconfirmed.on {
                self.unconfirmed = nil
                self.applyFailed = false
                if self.state?.takes(unconfirmed) != false { self.record(unconfirmed) }
            }
            if let request = self.pending {
                self.pending = nil
                self.applyFailed = false
                if let state = self.state, state.on != observed {
                    self.record(QuietState(on: observed, since: nextTimestamp()))
                    if let state = self.state, request.since < state.since { return }
                }
                if request.on != observed {
                    _ = await ShortcutsTool.run(request.on ? .on : .off)
                    guard self.enabled, self.setupID == id else { return }
                    let actual = await ShortcutsTool.confirmedStatus(expected: request.on, read: { await self.readStatus() })
                    guard self.enabled, self.setupID == id else { return }
                    self.current = actual
                }
                if self.current == request.on { self.record(request) }
                else {
                    self.unconfirmed = request
                    self.applyFailed = true
                    if let current = self.current, self.state?.on != current {
                        self.record(QuietState(on: current, since: nextTimestamp()))
                    }
                }
            } else if self.state?.on != observed {
                let since = self.state == nil ? 0 : self.nextTimestamp()
                self.record(QuietState(on: observed, since: since))
            } else if self.current != nil, let state = self.state {
                // A failed read or a newly enabled switch may have left peers waiting.
                if !self.didAnnounce { self.record(state) }
            }
        }
    }

    private var didAnnounce = false
    private func nextTimestamp() -> UInt64 {
        let last = state?.since ?? 0
        return max(FeatureWire.now(), last == .max ? last : last + 1)
    }

    private func record(_ value: QuietState) {
        let shouldBroadcast = state != value || !didAnnounce
        state = value
        defaults.set(try? JSONEncoder().encode(value), forKey: "Nexus.quietState")
        didAnnounce = true
        if shouldBroadcast { for id in peers() { greet(id) } }
    }

}

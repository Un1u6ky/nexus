import AppKit
import CoreGraphics
import NexusCore

public enum PresenceRule {
    /// Five minutes without a key or a mouse move count as idle.
    public static let idleAfter: TimeInterval = 300

    public static func state(locked: Bool, idleSeconds: TimeInterval) -> PresenceKind {
        if locked { return .locked }
        return idleSeconds >= idleAfter ? .idle : .active
    }

    /// A device heard from gets this computer's state back when it was not told in the last half minute. Two
    /// computers that both answer stop after one round: the answer finds the state just sent.
    public static let answerAfter: TimeInterval = 30

    public static func answers(lastSent: Date?, now: Date) -> Bool {
        guard let lastSent else { return true }
        return now.timeIntervalSince(lastSent) >= answerAfter
    }
}

/// Watches whether someone is at this Mac: active, idle for five minutes, or locked.
@MainActor
public final class PresenceMonitor {
    public private(set) var state: PresenceKind = .active
    public private(set) var since = FeatureWire.now()
    public var onChange: ((PresenceState) -> Void)?
    private var locked = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    public init() {}

    public var current: PresenceState { PresenceState(state: state, since: since) }

    /// Whether the screen is locked now.
    public var isLocked: Bool { locked }

    /// Seconds since the last key press or mouse move.
    public static var idleSeconds: TimeInterval {
        let anyInput = CGEventType(rawValue: ~0) ?? .null
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    public func start() {
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.locked = true; self?.evaluate() }
        })
        observers.append(center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.locked = false; self?.evaluate() }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.evaluate() }
        }
    }

    private func evaluate() {
        let anyInput = CGEventType(rawValue: ~0) ?? .null
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        let next = PresenceRule.state(locked: locked, idleSeconds: idle)
        guard next != state else { return }
        state = next
        since = FeatureWire.now()
        onChange?(current)
    }
}

/// What the other trusted devices last said about themselves.
public struct PresenceBook {
    public private(set) var states: [UUID: PresenceState] = [:]

    public init() {}

    public mutating func receive(_ json: String, from id: UUID) {
        if let state = FeatureWire.decode(PresenceState.self, json) {
            states[id] = state
        }
    }

    public func label(for id: UUID) -> String? {
        states[id]?.state.label
    }
}

/// When to lock this Mac because the chosen phone went away, as Dynamic Lock does on Windows: the phone's
/// Bluetooth signal is gone or weak for a while, and nobody has used the Mac for half a minute.
public struct AwayRule: Equatable {
    /// A signal weaker than this counts as far. Close by is about -50 to -70 dBm.
    public var farRSSI: Double = -85
    /// Lock when the signal stayed far this long.
    public var farFor: TimeInterval = 25
    /// Lock when the phone was not heard at all for this long.
    public var goneAfter: TimeInterval = 45
    /// Never lock while someone is using the Mac.
    public var idleAtLeast: TimeInterval = 30
    /// After a pause this long the next signal starts the average anew.
    public var signalFresh: TimeInterval = 10

    public init() {}
}

/// Follows one phone's signal and says when the Mac should lock. It locks once, then waits until the phone
/// is heard again, so a phone that stays away does not lock the Mac again right after you unlock it.
public struct AwayWatch {
    public var rule = AwayRule()
    public private(set) var lastHeard: Date?
    public private(set) var signal: Double?
    private var farSince: Date?
    private var armed = false

    public init() {}

    public mutating func heard(rssi: Int, at now: Date) {
        let value = Double(rssi)
        // After a pause the old average says nothing about where the phone is now, so it starts again.
        let fresh = lastHeard.map { now.timeIntervalSince($0) <= rule.signalFresh } ?? false
        signal = fresh ? signal.map { $0 * 0.7 + value * 0.3 } ?? value : value
        lastHeard = now
        armed = true
        if (signal ?? value) < rule.farRSSI {
            farSince = farSince ?? now
        } else {
            farSince = nil
        }
    }

    public func shouldLock(now: Date, idle: TimeInterval, locked: Bool) -> Bool {
        guard armed, !locked, idle >= rule.idleAtLeast else { return false }
        let gone = lastHeard.map { now.timeIntervalSince($0) >= rule.goneAfter } ?? false
        let far = farSince.map { now.timeIntervalSince($0) >= rule.farFor } ?? false
        return gone || far
    }

    public mutating func locked() {
        armed = false
        farSince = nil
        signal = nil
    }

    public mutating func reset() {
        self = AwayWatch()
    }
}

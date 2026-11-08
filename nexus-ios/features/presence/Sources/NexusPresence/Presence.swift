import Foundation
import SwiftUI

/// What this iPhone tells trusted computers about itself, and what they told it.
enum PhonePresence {
    /// iOS hides the app's files while the phone is locked with a passcode; that is the lock signal.
    static func state(phase: ScenePhase, protectedDataAvailable: Bool) -> PresenceKind {
        if !protectedDataAvailable { return .locked }
        switch phase {
        case .active: return .active
        case .inactive: return .active
        case .background: return .background
        @unknown default: return .background
        }
    }
}

struct PresenceBook: Equatable {
    private(set) var states: [UUID: PresenceState] = [:]

    mutating func receive(_ json: String, from id: UUID) {
        if let state = FeatureWire.decode(PresenceState.self, json) {
            states[id] = state
        }
    }

    func label(for id: UUID) -> String? {
        states[id]?.state.label
    }
}

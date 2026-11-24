import SwiftUI

/// Fades a waiting icon for a few seconds after it appears, then lets it stand still.
/// A pulse that never stops redraws the window on every frame. Remote desktop does not link NexusCore,
/// so it keeps this small copy of `waitingEffect(pulse: true)`; the virtual display uses it too.
public struct WaitingPulse: ViewModifier {
    @State private var active = true

    public init() {}

    public func body(content: Content) -> some View {
        content
            .symbolEffect(.pulse, isActive: active)
            .task {
                active = true
                try? await Task.sleep(for: .seconds(8))
                active = false
            }
    }
}

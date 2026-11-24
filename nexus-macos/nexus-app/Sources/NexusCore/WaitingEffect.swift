import SwiftUI

/// The animation of an icon that waits for something, such as "Looking for devices…".
/// It runs for a few seconds after the page opens and then stands still: a symbol effect that never stops
/// redraws the window on every frame, and kept an idle Nexus at a few percent of the processor.
public struct WaitingEffect: ViewModifier {
    let pulse: Bool
    @State private var active = true

    public init(pulse: Bool) {
        self.pulse = pulse
    }

    public func body(content: Content) -> some View {
        Group {
            if pulse {
                content.symbolEffect(.pulse, isActive: active)
            } else {
                content.symbolEffect(.variableColor.iterative.reversing, isActive: active)
            }
        }
        .task {
            active = true
            try? await Task.sleep(for: .seconds(8))
            active = false
        }
    }
}

public extension View {
    /// Animates a waiting icon for a few seconds after it appears. `pulse` fades it; otherwise its layers light up in turn.
    func waitingEffect(pulse: Bool = false) -> some View {
        modifier(WaitingEffect(pulse: pulse))
    }
}

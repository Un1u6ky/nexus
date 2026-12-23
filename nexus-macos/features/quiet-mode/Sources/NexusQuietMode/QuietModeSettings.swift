import SwiftUI

/// Do Not Disturb controls at the top of Phone › Notifications.
public struct QuietModeSettings: View {
    @ObservedObject var quiet: QuietMode

    public init(quiet: QuietMode) {
        self.quiet = quiet
    }

    public var body: some View {
        Toggle("Share Do Not Disturb", isOn: Binding(get: { quiet.enabled }, set: quiet.setEnabled))
        if quiet.enabled {
            switch quiet.setupStatus {
            case .checking:
                ProgressView("Checking Focus shortcuts…")
            case .preparing:
                ProgressView("Preparing Focus shortcuts…")
            case .confirming:
                Text("Confirm Add Shortcut in Shortcuts. Nexus will open the next command automatically.")
                    .foregroundStyle(.secondary)
            case .missing:
                Text("Nexus prepares the required Focus shortcuts. Confirm the imports once in Shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Set up Focus automatically", action: quiet.setupShortcuts)
            case .failed:
                Text("Could not prepare Focus shortcuts. Check your internet connection and try again.")
                    .foregroundStyle(.red)
                Button("Set up Focus automatically", action: quiet.setupShortcuts)
            case .ready:
                if quiet.applyFailed {
                    Text("Could not change Focus. Check your shortcuts.").foregroundStyle(.red)
                    Button("Set up Focus automatically", action: quiet.setupShortcuts)
                }
                if let current = quiet.current {
                    Toggle("Do not disturb", isOn: Binding(get: { current }, set: quiet.setLocal))
                        .disabled(quiet.busy)
                } else if !quiet.busy && !quiet.applyFailed {
                    Text("Could not read Focus status. Check your shortcuts.").foregroundStyle(.red)
                    Button("Set up Focus automatically", action: quiet.setupShortcuts)
                }
            }
        }
    }
}

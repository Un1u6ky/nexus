import SwiftUI

struct AudioStatusView: View {
    var detail: String
    var microphoneOn: Bool
    var connected: Bool
    var stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: microphoneOn ? "mic.fill" : "mic.slash.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background((microphoneOn ? Color.red : Color.gray).gradient, in: Circle())
                    .symbolEffect(.pulse, isActive: microphoneOn)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Microphone")
                        .font(.headline)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(microphoneOn ? String(localized: "On") : String(localized: "Off"))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .foregroundStyle(microphoneOn ? Color.red : Color.secondary)
                    .background((microphoneOn ? Color.red : Color.secondary).opacity(0.15), in: Capsule())
            }
            HStack {
                Label(connected ? String(localized: "Connected") : String(localized: "Not connected"), systemImage: connected ? "link" : "link.badge.plus")
                    .font(.subheadline)
                    .foregroundStyle(connected ? Color.primary : Color.secondary)
                Spacer()
                Button("Stop", role: .destructive, action: stop)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!connected)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

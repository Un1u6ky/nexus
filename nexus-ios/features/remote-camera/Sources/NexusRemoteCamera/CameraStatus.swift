import SwiftUI

enum CaptureStatus {
    static func power(_ name: String, on: Bool) -> String {
        "\(name): \(on ? "On" : "Off")"
    }

    static func connection(_ connected: Bool) -> String {
        "Connection: \(connected ? "Connected" : "Not connected")"
    }
}

/// A camera or microphone a computer can use: its name, Connected or Not connected under it, and Stop on the
/// right, which lights up while a computer is connected. Extra content (the microphone level) goes underneath.
struct CaptureCard<Extra: View>: View {
    var symbol: String
    var title: LocalizedStringKey
    var color: Color
    var detail: String
    var on: Bool
    var connected: Bool
    var stop: () -> Void
    @ViewBuilder var extra: () -> Extra

    /// The everyday state lines. The card already says these with Connected or Not connected.
    static var usual: Set<String> {
        [String(localized: "Waiting for a PC."), String(localized: "Connected."), String(localized: "Starting…"), String(localized: "Not connected."), String(localized: "Stopped.")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background((on ? color : Color.gray).gradient, in: Circle())
                    .symbolEffect(.pulse, isActive: on)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(connected ? String(localized: "Connected") : String(localized: "Not connected"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !detail.isEmpty, !Self.usual.contains(detail) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
                if connected {
                    Button("Stop", role: .destructive, action: stop)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                } else {
                    Button("Stop", action: stop)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(true)
                }
            }
            extra()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}

struct CameraStatusView: View {
    var detail: String
    var cameraOn: Bool
    var connected: Bool
    var stop: () -> Void

    var body: some View {
        CaptureCard(symbol: cameraOn ? "video.fill" : "video.slash.fill", title: "Camera", color: .pink, detail: detail, on: cameraOn, connected: connected, stop: stop) {
            EmptyView()
        }
    }
}

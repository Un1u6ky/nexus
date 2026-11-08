import SwiftUI

enum CaptureStatus {
    static func power(_ name: String, on: Bool) -> String {
        "\(name): \(on ? "On" : "Off")"
    }

    static func connection(_ connected: Bool) -> String {
        "Connection: \(connected ? "Connected" : "Not connected")"
    }
}

struct CameraStatusView: View {
    var detail: String
    var cameraOn: Bool
    var connected: Bool
    var stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: cameraOn ? "video.fill" : "video.slash.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background((cameraOn ? Color.pink : Color.gray).gradient, in: Circle())
                    .symbolEffect(.pulse, isActive: cameraOn)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Camera")
                        .font(.headline)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(cameraOn ? String(localized: "On") : String(localized: "Off"))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .foregroundStyle(cameraOn ? Color.pink : Color.secondary)
                    .background((cameraOn ? Color.pink : Color.secondary).opacity(0.15), in: Capsule())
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

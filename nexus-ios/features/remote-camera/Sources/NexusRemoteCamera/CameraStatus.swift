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
        VStack(alignment: .leading, spacing: 16) {
            Text(detail)
                .font(.title3)
            Text(CaptureStatus.power("Camera", on: cameraOn))
            Text(CaptureStatus.connection(connected))
            Button("Stop", action: stop)
                .disabled(!connected)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

import SwiftUI

struct AudioStatusView: View {
    var detail: String
    var microphoneOn: Bool
    var connected: Bool
    var stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(detail)
                .font(.title3)
            Text(CaptureStatus.power("Microphone", on: microphoneOn))
            Text(CaptureStatus.connection(connected))
            Button("Stop", action: stop)
                .disabled(!connected)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

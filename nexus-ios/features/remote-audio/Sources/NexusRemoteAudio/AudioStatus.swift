import SwiftUI

struct AudioStatusView: View {
    var detail: String
    var microphoneOn: Bool
    var connected: Bool
    var level: Double
    var stop: () -> Void

    var body: some View {
        CaptureCard(symbol: microphoneOn ? "mic.fill" : "mic.slash.fill", title: "Microphone", color: .red, detail: detail, on: microphoneOn, connected: connected, stop: stop) {
            if connected && microphoneOn {
                LevelBar(level: level)
            }
        }
    }
}

/// How loud a block of 16-bit little-endian mono PCM is, from 0 (silence) to 1, on a 50 dB scale like a level meter.
enum MicLevel {
    static func of(_ pcm: Data) -> Double {
        let count = pcm.count / 2
        guard count > 0 else { return 0 }
        var sum = 0.0
        pcm.withUnsafeBytes { raw in
            for index in 0..<count {
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
                sum += sample * sample
            }
        }
        let rms = (sum / Double(count)).squareRoot()
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return min(1, max(0, (db + 50) / 50))
    }
}

/// A bar that follows the microphone while a computer listens.
struct LevelBar: View {
    var level: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(level > 0.85 ? Color.orange : Color.green)
                    .frame(width: geometry.size.width * min(1, max(0, level)))
                    .animation(.linear(duration: 0.09), value: level)
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Microphone level")
        .accessibilityValue(Text(verbatim: "\(Int((level * 100).rounded())) %"))
    }
}

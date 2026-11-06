import AVFoundation
import Foundation
import SwiftUI

struct FindPeer: Identifiable, Equatable {
    var id: UUID
    var name: String
}

struct FindDeviceScreen: View {
    var peers: [FindPeer]
    var playingHere: Bool
    var play: (UUID) -> Void
    var stopRemote: (UUID) -> Void
    var stopHere: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Play a sound on a trusted device that is nearby. This iPhone does not search for itself.")
                .foregroundStyle(.secondary)
            if playingHere {
                HStack {
                    Text("This iPhone is playing a sound.")
                    Spacer()
                    Button("Stop", action: stopHere)
                }
            }
            if peers.isEmpty {
                Text("No trusted device is nearby.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(peers) { peer in
                    HStack {
                        Text(peer.name)
                        Spacer()
                        Button("Play sound") { play(peer.id) }
                        Button("Stop") { stopRemote(peer.id) }
                    }
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

final class FindAlarm {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private var attached = false
    private var generation = 0
    private(set) var playing = false
    var onStop: (() -> Void)?

    @discardableResult
    func play() -> Bool {
        stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            // In the background iOS does not let this app interrupt other audio. Mixed with it, the sound may start.
            do {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
            } catch {
                return false
            }
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(FindTone.samples.count)) else { return false }
        buffer.frameLength = buffer.frameCapacity
        FindTone.samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData?[0].update(from: source.baseAddress!, count: source.count)
        }
        if !attached {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            attached = true
        }
        do {
            try engine.start()
        } catch {
            return false
        }
        let token = generation
        player.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.playing = false
                self.onStop?()
            }
        }
        player.play()
        playing = true
        return true
    }

    func stop() {
        generation += 1
        let wasPlaying = playing
        player.stop()
        engine.stop()
        playing = false
        if wasPlaying {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }
}

enum FindTone {
    static let samples: [Float] = {
        let rate = 48_000
        let count = rate * 20
        var out = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / Double(rate)
            let cycle = time.truncatingRemainder(dividingBy: 0.6)
            guard cycle < 0.22 else { continue }
            let low = sin(2 * Double.pi * 880 * time)
            let high = sin(2 * Double.pi * 3520 * time)
            out[index] = Float(low * 0.62 + high * 0.33)
        }
        return out
    }()
}

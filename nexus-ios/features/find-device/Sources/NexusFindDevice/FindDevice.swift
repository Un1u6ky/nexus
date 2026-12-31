import AVFoundation
import Foundation
import SwiftUI

struct FindPeer: Identifiable, Equatable {
    var id: UUID
    var name: String
}

/// The page lists peers with a mark from the window, which knows each device's platform.
struct FindDeviceScreen<Mark: View>: View {
    var peers: [FindPeer]
    @ViewBuilder var mark: (FindPeer) -> Mark
    var playingHere: Bool
    var play: (UUID) -> Void
    var stopRemote: (UUID) -> Void
    var stopHere: () -> Void

    var body: some View {
        List {
            if playingHere {
                Section {
                    HStack {
                        Label(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("This iPad is playing a sound.") : LocalizedStringKey("This iPhone is playing a sound."), systemImage: "speaker.wave.3.fill")
                            .symbolEffect(.variableColor.iterative, isActive: true)
                        Spacer()
                        Button("Stop", action: stopHere)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            Section {
                if peers.isEmpty {
                    Label("No trusted device is nearby.", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(peers) { peer in
                        HStack(spacing: 12) {
                            mark(peer)
                                .frame(width: 24, height: 24)
                                .foregroundStyle(.tint)
                                .frame(width: 32)
                            Text(peer.name)
                                .fontWeight(.medium)
                            Spacer()
                            Button {
                                stopRemote(peer.id)
                            } label: {
                                Image(systemName: "stop.fill")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Stop")
                            Button {
                                play(peer.id)
                            } label: {
                                Image(systemName: "speaker.wave.2.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("Play sound")
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Nearby devices")
            } footer: {
                Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("Play a sound on a trusted device that is nearby. This iPad does not search for itself.") : LocalizedStringKey("Play a sound on a trusted device that is nearby. This iPhone does not search for itself."))
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// Find on a device's own page: one button that rings the device, then stops it. The app keeps `ringing`: it goes
/// back to Play sound after 20 seconds, when the other device stops by itself, or when its sound is stopped there.
struct FindSoundButton: View {
    var online: Bool
    var ringing: Bool
    var play: () -> Void
    var stop: () -> Void

    var body: some View {
        Button {
            if ringing { stop() } else { play() }
        } label: {
            Label {
                Text(ringing ? LocalizedStringKey("Stop sound") : LocalizedStringKey("Play sound"))
            } icon: {
                Image(systemName: ringing ? "stop.fill" : "speaker.wave.3.fill")
                    .symbolEffect(.variableColor.iterative, isActive: ringing)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(ringing ? .red : .orange)
        .controlSize(.large)
        .disabled(!online && !ringing)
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
            let token = generation
            player.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.playing = false
                    self.onStop?()
                }
            }
            // The old play() raises an Objective-C exception when the output route fails. The 27+ API
            // returns that failure here instead of leaving a Swift task with a damaged executor.
            if #available(iOS 27.0, *) {
                try player.playAudio()
            } else {
                player.play()
            }
            playing = true
            return true
        } catch {
            stop()
            return false
        }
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

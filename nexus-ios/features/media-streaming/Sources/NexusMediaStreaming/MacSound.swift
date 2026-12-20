import AVFoundation
import MediaPlayer
import ReplayKit
import SwiftUI

/// Int16 interleaved PCM from the stream into the float planes AVAudioEngine plays.
enum PCMUnpack {
    static func planes(_ data: Data, channels: Int) -> [[Float]] {
        guard channels > 0 else { return [] }
        let samples = data.count / 2
        let frames = samples / channels
        var planes = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
        data.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Int16.self)
            for frame in 0..<frames {
                for channel in 0..<channels {
                    planes[channel][frame] = Float(Int16(littleEndian: values[frame * channels + channel])) / 32768
                }
            }
        }
        return planes
    }
}

/// How much sound waits before playing starts, and when old sound is dropped so the delay does not grow.
struct JitterRule {
    var startAfter: TimeInterval = 0.12
    var dropAbove: TimeInterval = 0.45

    func shouldDrop(queued: TimeInterval) -> Bool { queued > dropAbove }
}

/// Plays the sound a computer streams to this iPhone. It keeps playing in the background, on the speaker,
/// headphones, or AirPods, under the audio background mode Nexus already has.
@MainActor
final class MacSoundPlayer: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var source: String?
    @Published private(set) var detail = String(localized: "Not playing.")
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var queued: TimeInterval = 0
    private let rule = JitterRule()
    private var started = false

    init() {
        engine.attach(node)
    }

    func open(sampleRate: UInt32, channels: UInt32, from name: String) {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(max(1, channels))) else { return }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playback, mode: .default, options: [])
        }
        try? session.setActive(true)
        engine.stop()
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        self.format = format
        queued = 0
        started = false
        do {
            try engine.start()
        } catch {
            detail = String(localized: "iOS did not start the sound.")
            return
        }
        playing = true
        source = name
        detail = String(localized: "Playing the sound of \(name).")
    }

    func push(_ data: Data) {
        guard playing, let format else { return }
        let planes = PCMUnpack.planes(data, channels: Int(format.channelCount))
        guard let frames = planes.first?.count, frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        for (index, plane) in planes.enumerated() {
            plane.withUnsafeBufferPointer { source in
                buffer.floatChannelData?[index].update(from: source.baseAddress!, count: frames)
            }
        }
        let length = Double(frames) / format.sampleRate
        if rule.shouldDrop(queued: queued) {
            // The network stalled and the sound piled up: start again from now instead of lagging behind.
            node.stop()
            queued = 0
            started = false
        }
        queued += length
        node.scheduleBuffer(buffer) { [weak self] in
            Task { @MainActor in self?.queued = max(0, (self?.queued ?? 0) - length) }
        }
        if !started, queued >= rule.startAfter {
            started = true
            node.play()
        }
    }

    func stopped(_ reason: String?) {
        node.stop()
        engine.stop()
        playing = false
        source = nil
        started = false
        queued = 0
        if let reason, !reason.isEmpty, reason != "stop" {
            detail = reason
        } else {
            detail = String(localized: "Not playing.")
        }
    }
}

/// The card in the Media tab.
struct MacSoundView: View {
    @ObservedObject var player: MacSoundPlayer
    var matchesDevice = true
    var stop: () -> Void

    var body: some View {
        let playing = matchesDevice && player.playing
        HStack(spacing: 14) {
            Image(systemName: playing ? "hifispeaker.fill" : "hifispeaker")
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background((playing ? Color.pink : Color.gray).gradient, in: Circle())
                .symbolEffect(.variableColor.iterative, isActive: playing)
            VStack(alignment: .leading, spacing: 2) {
                Text("Computer sound").fontWeight(.medium)
                Text(matchesDevice ? player.detail : String(localized: "Not playing."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if playing {
                Button("Stop", action: stop)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Holds the system broadcast picker that iOS needs in the window, so a button of Nexus's own can press it.
/// A see-through picker laid over the button did not get the tap, so the picker stays hidden and is pressed in code.
@MainActor
final class BroadcastTrigger: ObservableObject {
    fileprivate weak var picker: RPSystemBroadcastPickerView?

    /// Opens iOS's own Start Broadcast sheet, aimed at the Nexus extension.
    func fire() {
        guard let picker else { return }
        for case let button as UIButton in picker.subviews {
            button.sendActions(for: .touchUpInside)
            return
        }
    }
}

/// The system broadcast picker, aimed at the Nexus extension. It is kept in the window but not seen.
struct BroadcastButton: UIViewRepresentable {
    let trigger: BroadcastTrigger

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = (Bundle.main.bundleIdentifier ?? "local.nexus.ios") + ".broadcast"
        picker.showsMicrophoneButton = false
        trigger.picker = picker
        return picker
    }

    func updateUIView(_ picker: RPSystemBroadcastPickerView, context: Context) {
        trigger.picker = picker
    }
}

/// The card in the Media tab that sends this iPhone's sound to a computer.
struct PhoneSoundView: View {
    var computers: [FeaturePeer]
    @Binding var target: UUID?
    var sharedData: Bool
    var sending: Bool
    @Binding var muteWhileSending: Bool

    /// The computer the broadcast goes to while it runs: the one the extension was started with.
    var sendingTo: PhoneSoundShare.Target?
    var device: UUID? = nil
    var prepareStart: (UUID) -> Bool
    @StateObject private var trigger = BroadcastTrigger()

    private var chosen: FeaturePeer? {
        if let device { return computers.first { $0.id == device } }
        if sending, let live = computers.first(where: { $0.id == sendingTo?.id }) { return live }
        return computers.first { $0.id == target } ?? computers.first
    }

    private var status: String {
        if sending { return String(localized: "Sending to \(sendingTo?.name ?? chosen?.name ?? "the computer")") }
        return chosen?.online == true ? String(localized: "Start sending") : String(localized: "Not connected.")
    }

    var body: some View {
        // One card: which computer, Start sending with its button, and the mute switch.
        Section {
            if !sharedData {
                Label(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("This build has no app group, so the broadcast extension cannot use the iPad's identity. Sign the Nexus and NexusBroadcast targets with an app group in Xcode.") : LocalizedStringKey("This build has no app group, so the broadcast extension cannot use the iPhone's identity. Sign the Nexus and NexusBroadcast targets with an app group in Xcode."), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
            } else if computers.isEmpty {
                Label("No trusted computer that plays phone sound is nearby.", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Computer", selection: Binding(get: { chosen?.id }, set: { target = $0 })) {
                    if chosen == nil { Text("Not connected").tag(nil as UUID?) }
                    ForEach(computers) { Text($0.name).tag(Optional($0.id)) }
                }
                // The computer is chosen before the broadcast starts. It can be changed once the broadcast stops.
                .disabled(sending)
                HStack(spacing: 12) {
                    Text(status)
                        .fontWeight(.medium)
                    Spacer(minLength: 8)
                    // iOS starts and stops a broadcast only from its own picker: the button presses the hidden one.
                    Button {
                        if sending {
                            trigger.fire()
                        } else if let chosen, prepareStart(chosen.id) {
                            trigger.fire()
                        }
                    } label: {
                        Text(sending ? LocalizedStringKey("Stop") : LocalizedStringKey("Start"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(sending ? .red : .accentColor)
                    .disabled(sending ? device != nil && sendingTo?.id != device : chosen?.online != true)
                    .background {
                        BroadcastButton(trigger: trigger)
                            .frame(width: 1, height: 1)
                            .opacity(0.01)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                Toggle(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("Mute this iPad while sending") : LocalizedStringKey("Mute this iPhone while sending"), isOn: $muteWhileSending)
            }
        } header: {
            Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("iPad sound on a computer") : LocalizedStringKey("iPhone sound on a computer"))
        }
    }
}

/// The media volume of this iPhone. iOS has no public call to set it; the slider inside a system volume
/// view does it, the same control Control Center shows, and iOS briefly shows its volume indicator.
/// The view has to be on screen in a window. iOS shows no volume indicator of its own while one is there,
/// so the app puts a hidden one at the root only while it has a volume to set.
@MainActor
enum PhoneVolume {
    fileprivate static weak var view: MPVolumeView?

    static var current: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    /// Sets the volume from 0 to 1. Returns false when the hidden volume view is not on screen yet.
    @discardableResult
    static func set(_ level: Float) -> Bool {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return false }
        let value = min(1, max(0, level))
        // The slider ignores a value set while it is still being laid out, so the change waits a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            slider.setValue(value, animated: false)
            slider.sendActions(for: .valueChanged)
        }
        // A view that only just came into the window can miss the first change, so it is checked once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard abs(AVAudioSession.sharedInstance().outputVolume - value) > 0.01 else { return }
            slider.setValue(value, animated: false)
            slider.sendActions(for: .valueChanged)
        }
        return true
    }
}

/// A system volume view that cannot be seen or touched, at the root of the app while `PhoneVolume` needs it.
struct HiddenVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        PhoneVolume.view = view
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        PhoneVolume.view = view
    }
}

/// When to mute this iPhone and when to bring its volume back, around the broadcast that sends its sound.
enum SendingMute {
    enum Step: Equatable {
        case none
        case mute(remember: Float)
        case restore(Float)
    }

    /// `remembered` is the volume saved when the phone was muted, nil when Nexus has not muted it.
    static func step(sending: Bool, enabled: Bool, remembered: Float?, current: Float) -> Step {
        if sending, enabled, remembered == nil, current > 0 {
            return .mute(remember: current)
        }
        // The broadcast ended, or the switch went off while it runs: the volume comes back at once.
        if let remembered, !(sending && enabled) {
            return .restore(remembered)
        }
        return .none
    }

    /// The hidden volume view is in the window only while there is a volume to set. The rest of the time
    /// the volume buttons show the system indicator as in any other app.
    static func needsVolumeView(_ step: Step) -> Bool { step != .none }

    /// How soon Nexus looks again when the hidden volume view was not in the window yet, and how many times
    /// before it leaves that to the look it takes every second.
    static let quickRetry: TimeInterval = 0.25
    static let quickTries = 8
}

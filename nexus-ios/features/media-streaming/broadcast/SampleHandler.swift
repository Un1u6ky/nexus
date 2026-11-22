import Foundation
import ReplayKit

/// The broadcast extension: while the person broadcasts to Nexus from Control Center or the Media tab,
/// iOS hands over the sound of the apps on screen. It goes to the chosen computer on the same sound stream
/// a Mac uses to play on the iPhone, only the other way. The picture is not used.
final class SampleHandler: RPBroadcastSampleHandler {
    private var client: NexusClient?
    private var target: PhoneSoundShare.Target?
    private var format: PhoneSoundPack.Format?
    /// Every call into the core runs here, and so does the shutdown: a block that was already sending finishes
    /// before the core goes away, and one that comes later finds no client. `ended` and `client` change only here.
    private let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "nexus.broadcast.sound")
        queue.setSpecific(key: SampleHandler.onQueue, value: true)
        return queue
    }()
    private static let onQueue = DispatchSpecificKey<Bool>()
    private var ended = false
    /// Writes the beat the app reads to know the broadcast is alive. It stops with the process.
    private var beat: DispatchSourceTimer?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let group = PhoneSoundShare.group, let data = PhoneSoundShare.dataDirectory, PhoneSoundShare.container != nil else {
            return stop(Self.text("Nexus could not open its shared data. The app group may need a paid Apple Developer Program membership."))
        }
        guard let target = PhoneSoundShare.target else {
            return stop(Self.text("Choose a computer on the Media tab in Nexus first."))
        }
        guard FileManager.default.fileExists(atPath: data.appendingPathComponent("identity.json").path) else {
            return stop(Self.text("Open Nexus once before sending the iPhone's sound."))
        }
        NexusClient.setKeychainGroup(group)
        do {
            let save = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-broadcast", isDirectory: true)
            let client = try NexusClient(dataDirectory: data, deviceName: PhoneSoundShare.deviceName ?? "iPhone", saveDirectory: save)
            try client.setCapabilities("file-transfer,media-streaming")
            client.deliverOnMain = false
            client.onMedia = { [weak self] event in
                if case .streamStopped(let reason) = event {
                    self?.stop(reason.isEmpty || reason == "stop" ? Self.text("\(target.name) stopped the sound.") : Self.text(String.LocalizationValue(reason)))
                }
            }
            client.listen()
            queue.sync {
                self.client = client
                self.target = target
            }
            PhoneSoundShare.markSending(true)
            let beat = DispatchSource.makeTimerSource(queue: queue)
            beat.schedule(deadline: .now() + PhoneSoundShare.beatEvery, repeating: PhoneSoundShare.beatEvery)
            beat.setEventHandler { [weak self] in
                guard let self, !self.ended else { return }
                PhoneSoundShare.sendingBeat = Date()
            }
            beat.resume()
            self.beat = beat
        } catch {
            stop(Self.text("Nexus could not start: \(Self.detail(error))"))
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp, let (format, data) = PhoneSoundPack.pack(sampleBuffer) else { return }
        let time = sampleBuffer.presentationTimeStamp
        let micros = time.isValid ? UInt64(max(0, time.seconds * 1_000_000)) : 0
        queue.async { [weak self] in
            guard let self, !self.ended, let client = self.client, let target = self.target else { return }
            if self.format != format {
                // The first block, or iOS changed the sound format: (re)open the stream in the new one.
                if self.format != nil { client.stopStream() }
                do {
                    try client.openStream(host: target.host, port: target.port, sampleRate: format.sampleRate, channels: format.channels)
                    self.format = format
                } catch {
                    self.stop(Self.text("\(target.name) could not be reached: \(Self.detail(error))"))
                    return
                }
            }
            try? client.sendStream(timestampUs: micros, bytes: data)
        }
    }

    override func broadcastFinished() {
        queue.sync {
            ended = true
            client?.stopStream()
            beat?.cancel()
            beat = nil
            PhoneSoundShare.markSending(false)
            client?.shutdown()
            client = nil
        }
    }

    /// The extension ships no strings of its own. The Russian comes from the Nexus app around it.
    private static let strings: Bundle = {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: app) ?? .main
    }()

    private static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: strings)
    }

    /// What went wrong, in the app's words: the core's message goes through the same Russian table.
    private static func detail(_ error: Error) -> String {
        guard let error = error as? NexusError else { return error.localizedDescription }
        switch error {
        case .io(let message), .invalidArgument(let message):
            if let network = networkMessage(message.lowercased()) {
                return text(String.LocalizationValue(network))
            }
            return message.isEmpty ? text("Something went wrong.") : text(String.LocalizationValue(message))
        default:
            return text(String.LocalizationValue(error.userMessage))
        }
    }

    /// Called from the core's callback thread and from the queue. It finishes on the queue.
    private func stop(_ reason: String) {
        if DispatchQueue.getSpecific(key: Self.onQueue) == nil {
            queue.async { [weak self] in self?.stop(reason) }
            return
        }
        guard !ended else { return }
        ended = true
        client?.stopStream()
        beat?.cancel()
        beat = nil
        PhoneSoundShare.markSending(false)
        finishBroadcastWithError(NSError(domain: "Nexus", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]))
    }
}

import Foundation
import ReplayKit

/// The broadcast extension: while the person broadcasts to Nexus from Control Center or the Media tab,
/// iOS hands over the sound of the apps on screen. It goes to the chosen computer on the same sound stream
/// a Mac uses to play on the iPhone, only the other way. The picture is not used.
final class SampleHandler: RPBroadcastSampleHandler {
    private var client: NexusClient?
    private var target: PhoneSoundShare.Target?
    private var format: PhoneSoundPack.Format?
    private let queue = DispatchQueue(label: "nexus.broadcast.sound")
    private var ended = false
    /// Writes the beat the app reads to know the broadcast is alive. It stops with the process.
    private var beat: DispatchSourceTimer?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let group = PhoneSoundShare.group, let data = PhoneSoundShare.dataDirectory, PhoneSoundShare.container != nil else {
            return stop("Nexus could not open its shared data. The app group may need a paid Apple Developer Program membership.")
        }
        guard let target = PhoneSoundShare.target else {
            return stop("Choose a computer on the Media tab in Nexus first.")
        }
        guard FileManager.default.fileExists(atPath: data.appendingPathComponent("identity.json").path) else {
            return stop("Open Nexus once before sending the iPhone's sound.")
        }
        NexusClient.setKeychainGroup(group)
        do {
            let save = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-broadcast", isDirectory: true)
            let client = try NexusClient(dataDirectory: data, deviceName: PhoneSoundShare.deviceName ?? "iPhone", saveDirectory: save)
            try client.setCapabilities("file-transfer,media-streaming")
            client.deliverOnMain = false
            client.onMedia = { [weak self] event in
                if case .streamStopped(let reason) = event {
                    self?.stop(reason.isEmpty || reason == "stop" ? "\(target.name) stopped the sound." : reason)
                }
            }
            client.listen()
            self.client = client
            self.target = target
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
            stop("Nexus could not start: \((error as? NexusError)?.userMessage ?? error.localizedDescription)")
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp, let client, let target, !ended,
              let (format, data) = PhoneSoundPack.pack(sampleBuffer) else { return }
        let time = sampleBuffer.presentationTimeStamp
        let micros = time.isValid ? UInt64(max(0, time.seconds * 1_000_000)) : 0
        queue.async { [weak self] in
            guard let self, !self.ended else { return }
            if self.format != format {
                // The first block, or iOS changed the sound format: (re)open the stream in the new one.
                if self.format != nil { client.stopStream() }
                do {
                    try client.openStream(host: target.host, port: target.port, sampleRate: format.sampleRate, channels: format.channels)
                    self.format = format
                } catch {
                    self.stop("\(target.name) could not be reached: \((error as? NexusError)?.userMessage ?? error.localizedDescription)")
                    return
                }
            }
            try? client.sendStream(timestampUs: micros, bytes: data)
        }
    }

    override func broadcastFinished() {
        ended = true
        client?.stopStream()
        beat?.cancel()
        beat = nil
        PhoneSoundShare.markSending(false)
        client?.shutdown()
        client = nil
    }

    private func stop(_ reason: String) {
        guard !ended else { return }
        ended = true
        client?.stopStream()
        beat?.cancel()
        beat = nil
        PhoneSoundShare.markSending(false)
        finishBroadcastWithError(NSError(domain: "Nexus", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]))
    }
}

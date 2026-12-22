import CoreVideo
import Foundation
import NexusRemoteAudio
import NexusRemoteCamera

/// Destination for the browser microphone's mono 48 kHz Int16 PCM.
public protocol WebAudioSink: AnyObject {
    func writePCM(_ samples: [Int16])
}

/// Destination for the browser camera's H.264 Annex-B frames.
public protocol WebVideoSink: AnyObject {
    func arm()
    func decode(bytes: Data, timestampUs: UInt64, keyframe: Bool)
    func reset()
}

/// Writes the browser microphone into the Nexus Microphone virtual input.
public final class SystemMicrophoneSink: WebAudioSink {
    public init() {}

    public func writePCM(_ samples: [Int16]) {
        SystemMicrophone.claim()
        SystemMicrophone.write(samples)
    }
}

/// Decodes the browser camera into the Nexus Camera picture other apps read.
public final class CameraPlaybackSink: WebVideoSink {
    public let playback: RemoteCameraPlayback

    public init(playback: RemoteCameraPlayback = RemoteCameraPlayback()) {
        self.playback = playback
    }

    public func arm() {
        playback.arm()
    }

    public func decode(bytes: Data, timestampUs: UInt64, keyframe: Bool) {
        playback.decode(bytes: bytes, timestampUs: timestampUs, keyframe: keyframe)
    }

    public func reset() {
        playback.reset()
    }
}

/// Turns the WebMedia event and the core's media notices from the browser into Nexus Microphone and
/// Nexus Camera. The tests pass recording sinks.
public final class WebMediaSource: @unchecked Sendable {
    private let audioSink: WebAudioSink
    private let videoSink: WebVideoSink
    private let lock = NSLock()
    private var cameraActive = false
    private var microphoneActive = false
    public var onStateChange: ((Bool, Bool) -> Void)?

    public init(audioSink: WebAudioSink = SystemMicrophoneSink(), videoSink: WebVideoSink = CameraPlaybackSink()) {
        self.audioSink = audioSink
        self.videoSink = videoSink
    }

    public var camera: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cameraActive
    }

    public var microphone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return microphoneActive
    }

    public var isActive: Bool {
        camera || microphone
    }

    /// Handles `{"camera":true,"microphone":true}` and the false stop form.
    public func handle(json: String) {
        guard let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let camera = (value["camera"] as? Bool) ?? false
        let microphone = (value["microphone"] as? Bool) ?? false
        lock.lock()
        let cameraChanged = camera != cameraActive
        let microphoneChanged = microphone != microphoneActive
        cameraActive = camera
        microphoneActive = microphone
        lock.unlock()
        if camera {
            if cameraChanged { videoSink.arm() }
        } else if cameraChanged {
            videoSink.reset()
        }
        if microphoneChanged {
            if microphone {
                SystemMicrophone.claim()
            }
        }
        if cameraChanged || microphoneChanged {
            onStateChange?(camera, microphone)
        }
    }

    public func audio(_ data: Data) {
        guard microphone, data.count >= 2, data.count % 2 == 0 else { return }
        let bytes = [UInt8](data)
        var samples = [Int16](repeating: 0, count: bytes.count / 2)
        for index in 0..<samples.count {
            let low = UInt16(bytes[index * 2])
            let high = UInt16(bytes[index * 2 + 1])
            samples[index] = Int16(bitPattern: low | (high << 8))
        }
        audioSink.writePCM(samples)
    }

    public func video(_ data: Data, timestampUs: UInt64, keyframe: Bool) {
        guard camera, !data.isEmpty else { return }
        videoSink.decode(bytes: data, timestampUs: timestampUs, keyframe: keyframe)
    }

    public func stop() {
        lock.lock()
        let was = cameraActive || microphoneActive
        cameraActive = false
        microphoneActive = false
        lock.unlock()
        videoSink.reset()
        if was {
            onStateChange?(false, false)
        }
    }
}

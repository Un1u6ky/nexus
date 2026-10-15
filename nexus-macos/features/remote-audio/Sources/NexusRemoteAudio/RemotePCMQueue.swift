import Foundation

/// Bounded PCM queue. Overflow drops the oldest samples so playback delay cannot grow.
public struct RemotePCMQueue {
    private let maxSamples: Int
    private let startSamples: Int
    private var samples: [Int16] = []
    private var playing = false

    public init(rate: Int, maxMilliseconds: Int, startMilliseconds: Int) {
        maxSamples = max(rate * maxMilliseconds / 1000, 1)
        startSamples = max(rate * startMilliseconds / 1000, 1)
    }

    public var count: Int { samples.count }

    public mutating func push(_ pcm: [Int16]) {
        samples.append(contentsOf: pcm)
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }
    }

    /// `nil` until the start threshold is reached, and again after an underrun.
    public mutating func pull(count: Int) -> [Int16]? {
        if count == 0 {
            return []
        }
        if !playing {
            if samples.count < startSamples {
                return nil
            }
            playing = true
        }
        if samples.count < count {
            playing = false
            return nil
        }
        let taken = Array(samples.prefix(count))
        samples.removeFirst(count)
        return taken
    }

    public mutating func reset() {
        samples.removeAll()
        playing = false
    }
}

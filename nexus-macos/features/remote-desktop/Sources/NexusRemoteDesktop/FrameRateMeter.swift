import Foundation

public struct FrameRateMeter: Sendable {
    private var windowStart: Int64 = 0
    private var frames = 0
    private var started = false

    public init() {}

    public mutating func advance(_ nowMs: Int64) -> Int? {
        frames += 1
        if !started {
            started = true
            windowStart = nowMs
            return nil
        }

        let elapsed = nowMs - windowStart
        if elapsed < 1000 {
            return nil
        }

        let fps = Int((Double(frames) * 1000.0 / Double(elapsed)).rounded())
        frames = 0
        windowStart = nowMs
        return fps
    }
}

final class FpsCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var meter = FrameRateMeter()

    func tick(_ nowMs: Int64) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return meter.advance(nowMs)
    }
}

import Foundation

/// Windows subscribes on the same connection it uses to send its rotating ID.
/// Keep only the latest command per subscriber so Stop can supersede a queued ring.
public struct LinkFind {
    private struct Subscriber {
        let device: UUID
        var seen: Date
        var pieces: [Data] = []
    }

    private var subscribers: [UUID: Subscriber] = [:]

    public init() {}

    public mutating func note(central: UUID, device: UUID, now: Date = Date()) {
        subscribers = subscribers.filter { $0.key == central || $0.value.device != device }
        if subscribers[central]?.device == device {
            subscribers[central]?.seen = now
        } else {
            subscribers[central] = Subscriber(device: device, seen: now)
        }
    }

    public mutating func forget(_ central: UUID) {
        subscribers[central] = nil
    }

    public func central(for device: UUID, now: Date = Date()) -> UUID? {
        subscribers.first {
            $0.value.device == device && now.timeIntervalSince($0.value.seen) < RadioTiming.sightingSeconds
        }?.key
    }

    /// The same F, index, count framing as iPhone notifications. A new piece zero resets assembly.
    public mutating func enqueue(_ packet: Data, for central: UUID, limit: Int) -> Bool {
        guard subscribers[central] != nil, packet.count == 155, limit >= 20 else { return false }
        let room = min(limit - 3, packet.count)
        let count = (packet.count + room - 1) / room
        subscribers[central]?.pieces = (0..<count).map { index in
            Data([0x46, UInt8(index), UInt8(count)]) + packet.dropFirst(index * room).prefix(room)
        }
        return true
    }

    public mutating func drain(_ central: UUID, send: (Data) -> Bool) {
        while let piece = subscribers[central]?.pieces.first, send(piece) {
            subscribers[central]?.pieces.removeFirst()
        }
    }
}

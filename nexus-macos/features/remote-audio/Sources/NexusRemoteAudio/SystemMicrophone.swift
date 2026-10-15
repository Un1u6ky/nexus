import Darwin
import Foundation

/// Mono PCM other Mac apps read as the "Nexus Microphone" input.
public enum SystemMicrophone {
    static let magic: UInt32 = 0x4E584D49
    static let capacity = 48_000
    private static let path = "/tmp/nexus-microphone"
    private static let livePath = "/tmp/nexus-microphone-live"
    private static let lock = NSLock()
    private static var map: UnsafeMutableRawPointer?
    private static var written: UInt32 = 0

    static func write(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let map = openMap() else { return }
        let ring = map.advanced(by: 16).assumingMemoryBound(to: Int16.self)
        var cursor = Int(written % UInt32(capacity))
        for sample in samples {
            ring[cursor] = sample
            cursor += 1
            if cursor == capacity { cursor = 0 }
        }
        written &+= UInt32(samples.count)
        OSMemoryBarrier()
        map.advanced(by: 12).storeBytes(of: written, as: UInt32.self)
    }

    /// The HAL driver shows "Nexus Microphone" only while this process is alive.
    public static func claim() {
        let data = Data("\(getpid())\n".utf8)
        try? data.write(to: URL(fileURLWithPath: livePath), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: livePath)
    }

    public static func release() {
        try? FileManager.default.removeItem(atPath: livePath)
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        guard let map = openMap() else { return }
        memset(map.advanced(by: 16), 0, capacity * MemoryLayout<Int16>.size)
    }

    private static func openMap() -> UnsafeMutableRawPointer? {
        if let map { return map }
        let bytes = 16 + capacity * MemoryLayout<Int16>.size
        let fd = Darwin.open(path, O_RDWR | O_CREAT, 0o666)
        guard fd >= 0 else { return nil }
        if ftruncate(fd, off_t(bytes)) != 0 {
            Darwin.close(fd)
            return nil
        }
        guard let pointer = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), pointer != MAP_FAILED else {
            Darwin.close(fd)
            return nil
        }
        Darwin.close(fd)
        pointer.storeBytes(of: magic, as: UInt32.self)
        pointer.advanced(by: 4).storeBytes(of: UInt32(48_000), as: UInt32.self)
        pointer.advanced(by: 8).storeBytes(of: UInt32(1), as: UInt32.self)
        pointer.advanced(by: 12).storeBytes(of: written, as: UInt32.self)
        map = pointer
        return pointer
    }
}

import Darwin
import Foundation

/// Mono PCM other Mac apps read as the "Nexus Microphone" input.
public enum SystemMicrophone {
    static let magic: UInt32 = 0x4E584D49
    static let capacity = 48_000
    /// coreaudiod can read the HAL plug-in directory. It cannot read /tmp, so a
    /// marker there never made the device appear.
    private static let sharePaths = [
        "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents/Resources/nexus-microphone",
        "/tmp/nexus-microphone",
    ]
    private static let livePaths = [
        "/Library/Audio/Plug-Ins/HAL/NexusMicrophone.driver/Contents/Resources/nexus-microphone-live",
        "/tmp/nexus-microphone-live",
    ]
    private static let lock = NSLock()
    private static var maps: [UnsafeMutableRawPointer] = []
    private static var mapped: [String: SharedMap] = [:]
    private static var lastCheck: TimeInterval = 0
    private static var written: UInt32 = 0

    /// One mapped share file and the inode it came from. Packaging replaces the
    /// driver bundle, and a map of the old file kept the Mac meter moving while
    /// every other app read silence from the new one.
    private struct SharedMap {
        let pointer: UnsafeMutableRawPointer
        let device: dev_t
        let inode: ino_t
    }

    static func write(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        openMaps(check: false)
        let cursor = written
        for map in maps {
            let ring = map.advanced(by: 16).assumingMemoryBound(to: Int16.self)
            var index = Int(cursor % UInt32(capacity))
            for sample in samples {
                ring[index] = sample
                index += 1
                if index == capacity { index = 0 }
            }
        }
        written &+= UInt32(samples.count)
        OSMemoryBarrier()
        for map in maps {
            map.advanced(by: 12).storeBytes(of: written, as: UInt32.self)
        }
    }

    /// The HAL driver shows "Nexus Microphone" only while this process is alive.
    public static func claim() {
        let data = Data("\(getpid())\n".utf8)
        for path in livePaths {
            writeLive(path, data)
        }
        lock.lock()
        openMaps(check: true)
        lock.unlock()
    }

    public static func release() {
        let empty = Data()
        for path in livePaths {
            writeLive(path, empty)
        }
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        openMaps(check: false)
        for map in maps {
            memset(map.advanced(by: 16), 0, capacity * MemoryLayout<Int16>.size)
        }
    }

    private static func writeLive(_ path: String, _ data: Data) {
        if FileManager.default.fileExists(atPath: path), let handle = FileHandle(forWritingAtPath: path) {
            do {
                try handle.truncate(atOffset: 0)
                if !data.isEmpty { try handle.write(contentsOf: data) }
                try handle.close()
            } catch {
                try? handle.close()
            }
            return
        }
        guard !data.isEmpty else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    }

    /// Maps the share files, and once a second checks that each path still names the
    /// file that is mapped. A replaced file is mapped again.
    private static func openMaps(check: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        guard check || maps.isEmpty || now - lastCheck >= 1 else { return }
        lastCheck = now
        let bytes = 16 + capacity * MemoryLayout<Int16>.size
        for path in sharePaths {
            var info = stat()
            if let current = mapped[path], stat(path, &info) == 0, info.st_dev == current.device, info.st_ino == current.inode {
                continue
            }
            if let stale = mapped.removeValue(forKey: path) {
                munmap(stale.pointer, bytes)
            }
            if let map = mapFile(path, bytes: bytes) {
                mapped[path] = map
            }
        }
        maps = sharePaths.compactMap { mapped[$0]?.pointer }
    }

    private static func mapFile(_ path: String, bytes: Int) -> SharedMap? {
        let fd = Darwin.open(path, O_RDWR | O_CREAT, 0o666)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            Darwin.close(fd)
            return nil
        }
        guard let pointer = adopt(fd, bytes: bytes) else { return nil }
        return SharedMap(pointer: pointer, device: info.st_dev, inode: info.st_ino)
    }

    private static func adopt(_ fd: Int32, bytes: Int) -> UnsafeMutableRawPointer? {
        if ftruncate(fd, off_t(bytes)) != 0 {
            Darwin.close(fd)
            return nil
        }
        guard let pointer = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), pointer != MAP_FAILED else {
            Darwin.close(fd)
            return nil
        }
        Darwin.close(fd)
        if pointer.load(as: UInt32.self) != magic {
            pointer.storeBytes(of: magic, as: UInt32.self)
            pointer.advanced(by: 4).storeBytes(of: UInt32(48_000), as: UInt32.self)
            pointer.advanced(by: 8).storeBytes(of: UInt32(1), as: UInt32.self)
            pointer.advanced(by: 12).storeBytes(of: written, as: UInt32.self)
        }
        return pointer
    }
}

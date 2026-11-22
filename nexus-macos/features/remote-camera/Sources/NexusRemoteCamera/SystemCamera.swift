import CoreImage
import CoreVideo
import Darwin
import Foundation

/// BGRA frames other Mac apps read as the "Nexus Camera" device.
public enum SystemCamera {
    static let width = 1920
    static let height = 1080
    static let magic: UInt32 = 0x4E58434D
    private static let header = 32
    private static let path = "/tmp/nexus-camera"
    private static let lock = NSLock()
    private static let context = CIContext()
    private static var map: UnsafeMutableRawPointer?
    private static var sequence: UInt32 = 0

    public static func prepare() {
        clear()
    }

    static func publish(_ buffer: CVPixelBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let map = openMap() else { return }
        guard let destination = blackBuffer() else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        guard image.extent.width > 1, image.extent.height > 1 else { return }
        let scale = min(CGFloat(width) / image.extent.width, CGFloat(height) / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let placed = scaled.transformed(by: CGAffineTransform(
            translationX: (CGFloat(width) - scaled.extent.width) / 2 - scaled.extent.origin.x,
            y: (CGFloat(height) - scaled.extent.height) / 2 - scaled.extent.origin.y
        ))
        context.render(placed, to: destination, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: CGColorSpaceCreateDeviceRGB())
        CVPixelBufferLockBaseAddress(destination, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(destination, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(destination) else { return }
        let row = CVPixelBufferGetBytesPerRow(destination)
        let pixels = map.advanced(by: header)
        for line in 0..<height {
            memcpy(pixels.advanced(by: line * width * 4), base.advanced(by: line * row), width * 4)
        }
        sequence &+= 1
        map.advanced(by: 12).storeBytes(of: sequence, as: UInt32.self)
        map.advanced(by: 16).storeBytes(of: UInt32(1), as: UInt32.self)
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        guard let map = openMap() else { return }
        memset(map.advanced(by: header), 0, width * height * 4)
        sequence &+= 1
        map.advanced(by: 12).storeBytes(of: sequence, as: UInt32.self)
        map.advanced(by: 16).storeBytes(of: UInt32(0), as: UInt32.self)
    }

    private static func openMap() -> UnsafeMutableRawPointer? {
        if let map { return map }
        let bytes = header + width * height * 4
        guard let fd = ownFile(path) else { return nil }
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
        pointer.advanced(by: 4).storeBytes(of: UInt32(width), as: UInt32.self)
        pointer.advanced(by: 8).storeBytes(of: UInt32(height), as: UInt32.self)
        map = pointer
        return pointer
    }

    /// /tmp is open to every user of this Mac. The frames file is opened only if it is a plain file of this user,
    /// never through a link someone else left there, and only this user can read it: the camera plug-ins and OBS
    /// run as this user.
    static func ownFile(_ path: String) -> Int32? {
        var fd = Darwin.open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT {
            fd = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid(),
              fchmod(fd, 0o600) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func blackBuffer() -> CVPixelBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer) == kCVReturnSuccess else {
            return nil
        }
        return buffer
    }
}

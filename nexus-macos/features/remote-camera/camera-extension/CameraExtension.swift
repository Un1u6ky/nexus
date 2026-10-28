import CoreMedia
import CoreMediaIO
import CoreVideo
import Darwin
import Foundation

private let cameraWidth = 1920
private let cameraHeight = 1080
private let cameraMagic: UInt32 = 0x4E58434D
private let cameraHeader = 32
private let cameraPath = "/tmp/nexus-camera"
private let deviceID = UUID(uuidString: "8F3C1E20-4A6B-4D5E-9C11-2B7A6E0D3F41")!
private let streamID = UUID(uuidString: "9A4D2F31-5B7C-4E6F-8D22-3C8B7F1E4052")!

@objc(NexusCameraProvider)
final class NexusCameraProvider: NSObject, CMIOExtensionProviderSource {
    private var provider: CMIOExtensionProvider!
    private let deviceSource = CameraDeviceSource()
    private let streamSource = CameraStreamSource()

    override init() {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: nil)
        let device = CMIOExtensionDevice(localizedName: "Nexus Camera", deviceID: deviceID, legacyDeviceID: "Nexus Camera", source: deviceSource)
        let stream = CMIOExtensionStream(localizedName: "Nexus Camera", streamID: streamID, direction: .source, clockType: .hostTime, source: streamSource)
        streamSource.stream = stream
        _ = try? device.addStream(stream)
        _ = try? provider.addDevice(device)
        CMIOExtensionProvider.startService(provider: provider)
    }

    func connect(to client: CMIOExtensionClient) throws {}

    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        CMIOExtensionProviderProperties(dictionary: [:])
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}

private final class CameraDeviceSource: NSObject, CMIOExtensionDeviceSource {
    var availableProperties: Set<CMIOExtensionProperty> { [] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        CMIOExtensionDeviceProperties(dictionary: [:])
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}
}

private final class CameraStreamSource: NSObject, CMIOExtensionStreamSource {
    weak var stream: CMIOExtensionStream?
    private let queue = DispatchQueue(label: "nexus.camera.extension")
    private var timer: DispatchSourceTimer?
    private var seen: UInt32 = 0
    private var lastPixels = Data(count: cameraWidth * cameraHeight * 4)
    private let formatsValue: [CMIOExtensionStreamFormat]

    override init() {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMPixelFormat_32BGRA,
            width: Int32(cameraWidth),
            height: Int32(cameraHeight),
            extensions: nil,
            formatDescriptionOut: &description
        )
        if let description {
            formatsValue = [CMIOExtensionStreamFormat(formatDescription: description, maxFrameDuration: CMTime(value: 1, timescale: 10), minFrameDuration: CMTime(value: 1, timescale: 60), validFrameDurations: nil)]
        } else {
            formatsValue = []
        }
        super.init()
    }

    var formats: [CMIOExtensionStreamFormat] { formatsValue }

    var availableProperties: Set<CMIOExtensionProperty> { [] }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        CMIOExtensionStreamProperties(dictionary: [:])
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }

    func startStream() throws {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667))
        timer.setEventHandler { [weak self] in
            self?.sendFrame()
        }
        self.timer = timer
        timer.resume()
    }

    func stopStream() throws {
        timer?.cancel()
        timer = nil
    }

    private func sendFrame() {
        guard let stream else { return }
        if let bytes = Self.readFrame(after: seen) {
            seen = bytes.sequence
            lastPixels = bytes.pixels
        }
        guard let sample = Self.sample(lastPixels) else { return }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let host = mach_absolute_time() * UInt64(timebase.numer) / UInt64(timebase.denom)
        stream.send(sample, discontinuity: [], hostTimeInNanoseconds: host)
    }

    private static func readFrame(after seen: UInt32) -> (sequence: UInt32, pixels: Data)? {
        let bytes = cameraHeader + cameraWidth * cameraHeight * 4
        let fd = Darwin.open(cameraPath, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        guard let pointer = mmap(nil, bytes, PROT_READ, MAP_SHARED, fd, 0), pointer != MAP_FAILED else { return nil }
        defer { munmap(pointer, bytes) }
        let magic = pointer.load(as: UInt32.self)
        let sequence = pointer.advanced(by: 12).load(as: UInt32.self)
        guard magic == cameraMagic, sequence != seen, sequence != 0 else { return nil }
        let pixels = Data(bytes: pointer.advanced(by: cameraHeader), count: cameraWidth * cameraHeight * 4)
        let again = pointer.advanced(by: 12).load(as: UInt32.self)
        guard again == sequence else { return nil }
        return (sequence, pixels)
    }

    private static func sample(_ pixels: Data) -> CMSampleBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, cameraWidth, cameraHeight, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let row = CVPixelBufferGetBytesPerRow(buffer)
            pixels.withUnsafeBytes { raw in
                guard let source = raw.baseAddress else { return }
                for line in 0..<cameraHeight {
                    memcpy(base.advanced(by: line * row), source.advanced(by: line * cameraWidth * 4), cameraWidth * 4)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr else { return nil }
        return sample
    }
}

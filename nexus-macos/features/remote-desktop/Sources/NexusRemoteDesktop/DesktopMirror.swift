import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

protocol ScreenCapturing: AnyObject {
    func start(excluding windowID: UInt32?, displayID: UInt32) async throws
    func stop()
}

final class DesktopMirror: NSObject, ScreenCapturing, SCStreamOutput, SCStreamDelegate {
    var onFrame: ((CVPixelBuffer) -> Void)?
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "nexus-screen")

    func start(excluding windowID: UInt32?, displayID: UInt32) async throws {
        stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let requested = displayID == 0 ? CGMainDisplayID() : displayID
        guard let display = content.displays.first(where: { $0.displayID == requested })
            ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() })
            ?? content.displays.first else {
            throw DesktopError.noDisplay
        }
        let shown = display.displayID
        var width = Int(CGDisplayPixelsWide(shown)) & ~1
        var height = Int(CGDisplayPixelsHigh(shown)) & ~1
        width = max(width, 2)
        height = max(height, 2)
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.queueDepth = 5
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        let excluded = windowID.map { id in content.windows.filter { $0.windowID == id } } ?? []
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = sampleBuffer.imageBuffer else { return }
        onFrame?(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {}
}

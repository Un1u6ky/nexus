import CoreVideo
import Foundation
import NexusWeb

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs(message + "\n", stderr)
        exit(1)
    }
}

func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer {
    let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
    ]
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes as CFDictionary, &buffer)
    check(status == kCVReturnSuccess && buffer != nil, "pixel buffer creates")
    let created = buffer!
    CVPixelBufferLockBaseAddress(created, [])
    if let y = CVPixelBufferGetBaseAddressOfPlane(created, 0) {
        memset(y, 0x40, CVPixelBufferGetBytesPerRowOfPlane(created, 0) * height)
    }
    if CVPixelBufferGetPlaneCount(created) > 1, let uv = CVPixelBufferGetBaseAddressOfPlane(created, 1) {
        memset(uv, 0x80, CVPixelBufferGetBytesPerRowOfPlane(created, 1) * (height / 2))
    }
    CVPixelBufferUnlockBaseAddress(created, [])
    return created
}

func containsSPSPPSIDR(_ data: Data) -> Bool {
    let bytes = [UInt8](data)
    var kinds: [UInt8] = []
    var index = 0
    while index + 4 < bytes.count {
        if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 0, bytes[index + 3] == 1 {
            kinds.append(bytes[index + 4] & 0x1f)
            index += 5
        } else {
            index += 1
        }
    }
    return kinds.contains(7) && kinds.contains(8) && kinds.contains(5)
}

// Screen plan: the browser quality scales the main display and never exceeds its native pixels.
do {
    let retina1080 = WebScreenPlan.captureSize(displayWidth: 3024, displayHeight: 1964, requestedWidth: 1920, requestedHeight: 1080)
    check(retina1080 == (1662, 1080), "1080p fits the Retina display aspect without a virtual desktop")
    let retina720 = WebScreenPlan.captureSize(displayWidth: 3024, displayHeight: 1964, requestedWidth: 1280, requestedHeight: 720)
    check(retina720 == (1108, 720), "720p fits the Retina display aspect")
    let retina4k = WebScreenPlan.captureSize(displayWidth: 3024, displayHeight: 1964, requestedWidth: 3840, requestedHeight: 2160)
    check(retina4k == (3024, 1964), "4K never upscales past the native display")
    let wide1080 = WebScreenPlan.captureSize(displayWidth: 1920, displayHeight: 1080, requestedWidth: 1920, requestedHeight: 1080)
    check(wide1080 == (1920, 1080), "a 16:9 display keeps its exact 1080p size")
    let tiny = WebScreenPlan.captureSize(displayWidth: 0, displayHeight: 0, requestedWidth: 1280, requestedHeight: 720)
    check(tiny == (1280, 720), "an unknown display falls back to the requested size")
}

// Encoder: keyframe carries SPS/PPS and IDR, a requested keyframe is forced.
do {
    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var frames: [(Data, Bool)] = []
    }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    let encoder = try WebH264Encoder(width: 640, height: 360, fps: 30, bitrate: 2_000_000) { data, _, keyframe in
        box.lock.lock()
        box.frames.append((data, keyframe))
        let count = box.frames.count
        box.lock.unlock()
        if count >= 3 { done.signal() }
    }
    let image = makePixelBuffer(width: 640, height: 360)
    let start = UInt64(Date().timeIntervalSince1970 * 1_000_000)
    encoder.encode(image, timestampUs: start)
    encoder.encode(image, timestampUs: start + 33_333)
    encoder.requestKeyframe()
    encoder.encode(image, timestampUs: start + 66_666)
    check(done.wait(timeout: .now() + 5) == .success, "encoder produces frames")
    box.lock.lock()
    let frames = box.frames
    box.lock.unlock()
    check(frames.count >= 3, "encoder produces at least three frames")
    check(frames[0].1, "the first frame is a keyframe")
    check(containsSPSPPSIDR(frames[0].0), "the keyframe carries SPS, PPS, and IDR")
    check(frames[2].1 && containsSPSPPSIDR(frames[2].0), "a requested frame is a keyframe with parameter sets")
    encoder.invalidate()
}

// Stream: a fake source emits through the encoder to the frame callback.
do {
    final class FakeSource: WebFrameSource {
        var onFailure: ((String) -> Void)?
        var stopped = false
        var started: (width: Int, height: Int, fps: Int)?
        var emit: ((CVPixelBuffer) -> Void)?
        func start(width: Int, height: Int, fps: Int, displayID: UInt32, emit: @escaping (CVPixelBuffer) -> Void) async throws {
            started = (width, height, fps)
            self.emit = emit
        }
        func stop() {
            stopped = true
            emit = nil
        }
    }
    final class Capture: @unchecked Sendable {
        let lock = NSLock()
        var frame: (Data, UInt16, UInt16, UInt16, Bool)?
    }
    let source = FakeSource()
    let capture = Capture()
    let semaphore = DispatchSemaphore(value: 0)
    let stream = WebScreenStream(onFrame: { data, _, keyframe, width, height, fps in
        capture.lock.lock()
        if capture.frame == nil { capture.frame = (data, width, height, fps, keyframe) }
        capture.lock.unlock()
        semaphore.signal()
    }, source: source)
    let running = DispatchSemaphore(value: 0)
    Task {
        do {
            try await stream.start(width: 640, height: 360, fps: 30, displayID: 0)
        } catch {
            fputs("stream start failed: \(error)\n", stderr)
            exit(1)
        }
        running.signal()
    }
    check(running.wait(timeout: .now() + 3) == .success, "stream starts")
    check(source.started?.width == 640 && source.started?.height == 360 && source.started?.fps == 30, "stream asks the source for the selected size and rate")
    source.emit?(makePixelBuffer(width: 640, height: 360))
    check(semaphore.wait(timeout: .now() + 5) == .success, "the stream emits an encoded frame")
    capture.lock.lock()
    let frame = capture.frame
    capture.lock.unlock()
    check(frame != nil, "the frame arrives")
    if let frame {
        check(frame.1 == 640 && frame.2 == 360 && frame.3 == 30, "the frame carries width, height, and fps")
        check(frame.4 && containsSPSPPSIDR(frame.0), "the first streamed frame is a keyframe")
    }
    stream.stop()
    check(source.stopped, "stopping the stream stops the source")
}

// Input: coordinates clamp, keys map, text inserts, and held state is released.
do {
    final class Recording: WebInputInjector {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 500)
        var trusted = true
        var promptCount = 0
        var moves: [CGPoint] = []
        var buttons: [(Int, Bool)] = []
        var keys: [(UInt16, Bool, CGEventFlags)] = []
        var texts: [String] = []
        var scrolls: [(Double, Double)] = []
        func isTrusted() -> Bool { trusted }
        func promptAccessibility() { promptCount += 1 }
        func currentPoint() -> CGPoint { .zero }
        func move(to point: CGPoint, dragging: Int?) { moves.append(point) }
        func button(at point: CGPoint, button: Int, down: Bool) { buttons.append((button, down)) }
        func scroll(deltaX: Double, deltaY: Double) { scrolls.append((deltaX, deltaY)) }
        func key(code: UInt16, down: Bool, flags: CGEventFlags) { keys.append((code, down, flags)) }
        func text(_ text: String) { texts.append(text) }
    }
    let injector = Recording()
    let controller = WebInputController(injector: injector, idleTimeout: 0.2)
    controller.handle(#"{"kind":"pointer","action":"move","x":0.2,"y":0.5}"#)
    check(injector.moves.isEmpty, "input before start is ignored")
    controller.handle(#"{"kind":"control","action":"start"}"#)
    controller.handle(#"{"kind":"pointer","action":"move","x":0.2,"y":0.5}"#)
    check(injector.moves.last == CGPoint(x: 200, y: 250), "normalized pointer lands in the display")
    controller.handle(#"{"kind":"pointer","action":"move","x":5,"y":-2}"#)
    check(injector.moves.last == CGPoint(x: 1000, y: 0), "coordinates clamp into the display")
    controller.handle(#"{"kind":"pointer","action":"button","button":0,"pressed":true,"x":0.2,"y":0.5}"#)
    controller.handle(#"{"kind":"key","action":"down","code":"KeyA","modifiers":["shift"]}"#)
    check(injector.keys.count == 1 && injector.keys[0].0 == 0 && injector.keys[0].1, "KeyA maps to the virtual code")
    check(injector.keys[0].2.contains(.maskShift), "modifiers become event flags")
    controller.handle(#"{"kind":"key","action":"text","text":"я"}"#)
    check(injector.texts == ["я"], "text goes through unicode insertion")
    Thread.sleep(forTimeInterval: 0.45)
    check(injector.buttons.last?.1 == false, "the idle timeout releases a held button")
    check(injector.keys.last?.1 == false, "the idle timeout releases a held key")
    controller.handle(#"{"kind":"pointer","action":"button","button":1,"pressed":true,"x":0.5,"y":0.5}"#)
    controller.handle(#"{"kind":"control","action":"release"}"#)
    check(injector.buttons.last?.1 == false, "release all lifts buttons")
    // Spaces/Mission Control need a held Control and the secondary-function flag on the arrow.
    let beforeGesture = injector.keys.count
    controller.handle(#"{"kind":"key","action":"down","code":"ArrowRight","key":"ArrowRight","modifiers":["control"]}"#)
    controller.handle(#"{"kind":"key","action":"up","code":"ArrowRight","key":"ArrowRight","modifiers":["control"]}"#)
    let gesture = Array(injector.keys.dropFirst(beforeGesture))
    check(gesture.count == 4, "a Control-arrow gesture presses and releases Control around the arrow")
    check(gesture.first?.0 == 59 && gesture.first?.1 == true, "Control goes down first")
    check(gesture[1].0 == 124 && gesture[1].1 && gesture[1].2.contains(.maskControl) && gesture[1].2.contains(.maskSecondaryFn), "the arrow carries the Control and secondary-function flags")
    check(gesture.last?.0 == 59 && gesture.last?.1 == false, "Control comes back up last")
    controller.handle(#"{"kind":"control","action":"stop"}"#)
    check(!controller.isActive, "stop ends control")

    let blocked = Recording()
    blocked.trusted = false
    let untrusted = WebInputController(injector: blocked)
    var errors: [(String, String)] = []
    untrusted.onError = { errors.append(($0, $1)) }
    untrusted.handle(#"{"kind":"control","action":"start"}"#)
    untrusted.handle(#"{"kind":"pointer","action":"move","x":0.5,"y":0.5}"#)
    check(blocked.moves.isEmpty, "untrusted input is dropped")
    check(errors.first?.0 == "no_accessibility" && blocked.promptCount == 1, "missing Accessibility is reported once")
}

// Media source: browser camera and microphone reach their sinks and stop cleanly.
do {
    final class AudioSink: WebAudioSink {
        var samples: [Int16] = []
        func writePCM(_ samples: [Int16]) { self.samples = samples }
    }
    final class VideoSink: WebVideoSink {
        var armed = 0
        var resets = 0
        var frames: [(Data, UInt64, Bool)] = []
        func arm() { armed += 1 }
        func decode(bytes: Data, timestampUs: UInt64, keyframe: Bool) { frames.append((bytes, timestampUs, keyframe)) }
        func reset() { resets += 1 }
    }
    let audio = AudioSink()
    let video = VideoSink()
    let source = WebMediaSource(audioSink: audio, videoSink: video)
    source.handle(json: #"{"camera":true,"microphone":true}"#)
    check(source.camera && source.microphone && video.armed == 1, "start arms both sources")
    source.audio(Data([0x00, 0x01, 0xff, 0x7f]))
    check(audio.samples == [256, 32767], "PCM is converted to Int16")
    source.video(Data([0, 0, 0, 1, 0x65, 1, 2]), timestampUs: 123, keyframe: true)
    check(video.frames.count == 1 && video.frames[0].1 == 123 && video.frames[0].2, "the camera frame reaches the decoder")
    source.handle(json: #"{"camera":false,"microphone":false}"#)
    check(!source.camera && !source.microphone && video.resets == 1, "stop releases both sources")
    source.audio(Data([0, 1]))
    check(audio.samples == [256, 32767], "audio is ignored after stop")
}

print("web runtime tests passed")

import CoreGraphics
import CoreVideo
import Metal
import MetalKit
import SwiftUI

public struct DesktopScreen: NSViewRepresentable {
    @ObservedObject var controller: DesktopController

    public init(controller: DesktopController) {
        self.controller = controller
    }

    public func makeNSView(context: Context) -> DesktopMTKView {
        let view = DesktopMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.controller = controller
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.delegate = view
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        // MTKView draws at 60 by default. A 120 Hz picture needs the screen's own rate.
        view.preferredFramesPerSecond = DesktopMTKView.fastestRate
        return view
    }

    public func updateNSView(_ nsView: DesktopMTKView, context: Context) {
        nsView.controller = controller
        nsView.needsDisplay = true
    }
}

public final class DesktopMTKView: MTKView, MTKViewDelegate {
    public weak var controller: DesktopController?
    private var bgraPipeline: MTLRenderPipelineState?
    private var yuvPipeline: MTLRenderPipelineState?
    private var cursorPipeline: MTLRenderPipelineState?
    private var cursorTexture: MTLTexture?
    private var cursorGeneration = -1
    private var cache: CVMetalTextureCache?
    private var vertices: MTLBuffer?
    private var commandQueue: MTLCommandQueue?

    public override var acceptsFirstResponder: Bool { true }
    /// The fastest screen on this Mac. A slower screen still syncs to its own rate.
    static var fastestRate: Int { max(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60, 60) }

    private var globeTap: CFMachPort?
    private var globeSource: CFRunLoopSource?
    private var heldModifiers = Set<UInt16>()
    private var functionHeld = false
    private var functionChord = false
    private var swallowUp = Set<UInt16>()

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
        if window == nil {
            stopGlobeTap()
            showOwnCursor()
        } else {
            startGlobeTap()
        }
        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Vertex { float2 position; float2 uv; };
        struct Raster { float4 position [[position]]; float2 uv; };
        vertex Raster desktopVertex(const device Vertex *vertices [[buffer(0)]], uint id [[vertex_id]]) {
            Raster out;
            out.position = float4(vertices[id].position, 0, 1);
            out.uv = vertices[id].uv;
            return out;
        }
        fragment float4 desktopFragment(Raster in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler sampler(filter::linear);
            return tex.sample(sampler, in.uv);
        }
        fragment float4 desktopFragmentYUV(Raster in [[stage_in]], texture2d<float> yTex [[texture(0)]], texture2d<float> uvTex [[texture(1)]]) {
            constexpr sampler sampler(filter::linear);
            float y = (yTex.sample(sampler, in.uv).r - 0.0625) * 1.164;
            float2 c = uvTex.sample(sampler, in.uv).rg - float2(0.5);
            float r = y + 1.596 * c.y;
            float g = y - 0.391 * c.x - 0.813 * c.y;
            float b = y + 2.018 * c.x;
            return float4(saturate(float3(r, g, b)), 1.0);
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "desktopVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "desktopFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        bgraPipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.fragmentFunction = library.makeFunction(name: "desktopFragmentYUV")
        yuvPipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        let cursorDescriptor = MTLRenderPipelineDescriptor()
        cursorDescriptor.vertexFunction = library.makeFunction(name: "desktopVertex")
        cursorDescriptor.fragmentFunction = library.makeFunction(name: "desktopFragment")
        cursorDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        cursorDescriptor.colorAttachments[0].isBlendingEnabled = true
        cursorDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        cursorDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        cursorDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        cursorDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        cursorPipeline = try? device.makeRenderPipelineState(descriptor: cursorDescriptor)
        var data: [Float] = [
            -1, -1, 0, 1,
            1, -1, 1, 1,
            -1, 1, 0, 0,
            1, 1, 1, 0,
        ]
        vertices = device.makeBuffer(bytes: &data, length: data.count * MemoryLayout<Float>.size)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        let cursor = controller?.cursorFrame()
        guard let drawable = currentDrawable, let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
        var kept: [AnyObject] = []
        if let controller, let (buffer, frameWidth, frameHeight) = controller.latestFrame(), let pass = currentRenderPassDescriptor, let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            draw(buffer, encoder: encoder, kept: &kept)
            drawCursor(cursor, frameWidth: frameWidth, frameHeight: frameHeight, encoder: encoder)
            encoder.endEncoding()
        }
        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime(kept) {}
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func draw(_ buffer: CVPixelBuffer, encoder: MTLRenderCommandEncoder, kept: inout [AnyObject]) {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        if format == kCVPixelFormatType_32BGRA, let bgraPipeline, let texture = texture(buffer, format: .bgra8Unorm, plane: 0) {
            kept.append(texture)
            encoder.setRenderPipelineState(bgraPipeline)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            return
        }
        guard let yuvPipeline,
              let luma = texture(buffer, format: .r8Unorm, plane: 0),
              let chroma = texture(buffer, format: .rg8Unorm, plane: 1) else { return }
        kept.append(luma)
        kept.append(chroma)
        encoder.setRenderPipelineState(yuvPipeline)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func texture(_ buffer: CVPixelBuffer, format: MTLPixelFormat, plane: Int) -> MTLTexture? {
        guard let device else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, plane)
        let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
        guard width > 0, height > 0 else { return nil }
        if let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead]
            if let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: plane) {
                return texture
            }
        }
        guard let cache else { return nil }
        var image: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, format, width, height, plane, &image)
        guard let image else { return nil }
        return CVMetalTextureGetTexture(image)
    }

    /// Over a virtual display the other computer's pointer is in the picture already, so this Mac's own would
    /// show twice. It is hidden while the mouse is over the view and shown again when it leaves or the view goes.
    /// A blank cursor rect alone was not enough: the SwiftUI host sets its own arrow over it.
    private static let blankCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
    private var ownCursorHidden = false
    private var cursorArea: NSTrackingArea?

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area)
        cursorArea = area
    }

    public override func resetCursorRects() {
        if DesktopWindow.showsDisplay {
            addCursorRect(bounds, cursor: Self.blankCursor)
        } else {
            super.resetCursorRects()
        }
    }

    public override func cursorUpdate(with event: NSEvent) {
        if DesktopWindow.showsDisplay {
            Self.blankCursor.set()
            hideOwnCursor()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    public override func mouseEntered(with event: NSEvent) {
        if DesktopWindow.showsDisplay { hideOwnCursor() }
    }

    public override func mouseExited(with event: NSEvent) {
        showOwnCursor()
    }

    private func hideOwnCursor() {
        guard !ownCursorHidden else { return }
        ownCursorHidden = true
        NSCursor.hide()
    }

    private func showOwnCursor() {
        guard ownCursorHidden else { return }
        ownCursorHidden = false
        NSCursor.unhide()
    }

    public override func mouseMoved(with event: NSEvent) {
        if DesktopWindow.showsDisplay { hideOwnCursor() }
        point(event)
    }
    public override func mouseDragged(with event: NSEvent) {
        if DesktopWindow.showsDisplay { hideOwnCursor() }
        point(event)
    }
    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        button(0, down: true, event)
    }
    public override func mouseUp(with event: NSEvent) { button(0, down: false, event) }
    public override func rightMouseDown(with event: NSEvent) { button(1, down: true, event) }
    public override func rightMouseUp(with event: NSEvent) { button(1, down: false, event) }

    public override func scrollWheel(with event: NSEvent) {
        controller?.scroll(Int16(clamping: Int(event.scrollingDeltaY.rounded())))
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return false }
        let flags = chordFlags(event)
        guard flags.contains(.command) || flags.contains(.control) else { return false }
        if event.keyCode == 0x31, flags == .control {
            switchLanguage(swallow: 0x31)
            return true
        }
        type(event, down: true)
        return true
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 0x31, chordFlags(event) == .control {
            switchLanguage(swallow: 0x31)
            return
        }
        type(event, down: true)
    }

    public override func keyUp(with event: NSEvent) {
        if swallowUp.remove(event.keyCode) != nil { return }
        type(event, down: false)
    }

    public override func flagsChanged(with event: NSEvent) {
        let code = event.keyCode
        if code == KeyModifiers.language {
            noteGlobe(event.modifierFlags.contains(.function))
            return
        }
        if code == 0x39 {
            let mask = mask(event)
            controller?.key(code, down: true, modifiers: mask)
            controller?.key(code, down: false, modifiers: mask)
            return
        }
        guard let down = modifierIsDown(code, event.modifierFlags) else {
            controller?.key(code, down: true, modifiers: mask(event))
            controller?.key(code, down: false, modifiers: mask(event))
            return
        }
        if down == heldModifiers.contains(code) { return }
        if down { heldModifiers.insert(code) } else { heldModifiers.remove(code) }
        controller?.key(code, down: down, modifiers: mask(event))
    }

    public override func resignFirstResponder() -> Bool {
        releaseHeldModifiers()
        return super.resignFirstResponder()
    }

    private func drawCursor(_ frame: DesktopCursorFrame?, frameWidth: Int, frameHeight: Int, encoder: MTLRenderCommandEncoder) {
        guard let frame, frame.active, frame.visible, frame.width > 1, frame.height > 1, frame.pixels.count == frame.width * frame.height * 4,
              let cursorPipeline, let texture = cursorTexture(frame) else { return }
        let viewWidth = bounds.width
        let viewHeight = bounds.height
        guard viewWidth > 0, viewHeight > 0, frameWidth > 0, frameHeight > 0 else { return }
        let scaleX = viewWidth / CGFloat(frameWidth)
        let scaleY = viewHeight / CGFloat(frameHeight)
        let left = (CGFloat(frame.x) - CGFloat(frame.hotX)) * scaleX
        let top = (CGFloat(frame.y) - CGFloat(frame.hotY)) * scaleY
        let width = CGFloat(frame.width) * scaleX
        let height = CGFloat(frame.height) * scaleY
        func ndcX(_ pixel: CGFloat) -> Float { Float(pixel / viewWidth * 2 - 1) }
        func ndcY(_ pixelFromTop: CGFloat) -> Float { Float(1 - pixelFromTop / viewHeight * 2) }
        var verts: [Float] = [
            ndcX(left), ndcY(top + height), 0, 1,
            ndcX(left + width), ndcY(top + height), 1, 1,
            ndcX(left), ndcY(top), 0, 0,
            ndcX(left + width), ndcY(top), 1, 0,
        ]
        encoder.setRenderPipelineState(cursorPipeline)
        encoder.setVertexBytes(&verts, length: verts.count * MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private func cursorTexture(_ frame: DesktopCursorFrame) -> MTLTexture? {
        if cursorGeneration == frame.generation, let cursorTexture {
            return cursorTexture
        }
        guard let device else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: frame.width, height: frame.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        frame.pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height), mipmapLevel: 0, withBytes: base, bytesPerRow: frame.width * 4)
        }
        cursorTexture = texture
        cursorGeneration = frame.generation
        return texture
    }

    private func type(_ event: NSEvent, down: Bool) {
        if down, event.modifierFlags.contains(.function) { functionChord = true }
        controller?.key(event.keyCode, down: down, modifiers: mask(event))
    }

    private func noteGlobe(_ down: Bool) {
        if down {
            functionHeld = true
            functionChord = false
            return
        }
        let chord = functionChord
        let wasHeld = functionHeld
        functionHeld = false
        functionChord = false
        if wasHeld, !chord { switchLanguage(swallow: nil) }
    }

    private func switchLanguage(swallow: UInt16?) {
        releaseHeldModifiers()
        if let swallow { swallowUp.insert(swallow) }
        controller?.key(KeyModifiers.language, down: true, modifiers: 0)
        controller?.key(KeyModifiers.language, down: false, modifiers: 0)
    }

    private func releaseHeldModifiers() {
        let codes = heldModifiers
        heldModifiers.removeAll()
        for code in codes {
            controller?.key(code, down: false, modifiers: 0)
        }
    }

    private func chordFlags(_ event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
    }

    private func mask(_ event: NSEvent) -> UInt8 {
        let flags = event.modifierFlags
        var mask: UInt8 = 0
        if flags.contains(.shift) { mask |= KeyModifiers.shift }
        if flags.contains(.control) { mask |= KeyModifiers.control }
        if flags.contains(.option) { mask |= KeyModifiers.option }
        if flags.contains(.command) { mask |= KeyModifiers.command }
        if flags.contains(.capsLock) { mask |= KeyModifiers.caps }
        return mask
    }

    private func modifierIsDown(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool? {
        switch code {
        case 0x38, 0x3C: flags.contains(.shift)
        case 0x3B, 0x3E: flags.contains(.control)
        case 0x3A, 0x3D: flags.contains(.option)
        case 0x37, 0x36: flags.contains(.command)
        default: nil
        }
    }

    private func startGlobeTap() {
        guard globeTap == nil, DesktopControl.isTrusted else { return }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let user = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, user in
            guard let user else { return Unmanaged.passUnretained(event) }
            let view = Unmanaged<DesktopMTKView>.fromOpaque(user).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = view.globeTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return view.globe(type: type, event: event)
        }, userInfo: user) else { return }
        globeTap = tap
        globeSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let globeSource { CFRunLoopAddSource(CFRunLoopGetMain(), globeSource, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopGlobeTap() {
        if let globeTap { CGEvent.tapEnable(tap: globeTap, enable: false) }
        if let globeSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), globeSource, .commonModes) }
        globeTap = nil
        globeSource = nil
    }

    private func globe(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard window?.firstResponder === self else { return Unmanaged.passUnretained(event) }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if code == KeyModifiers.language {
            let down = event.flags.contains(.maskSecondaryFn) || type == .keyDown
            if type == .keyUp { noteGlobe(false) } else { noteGlobe(down) }
            return nil
        }
        let flags = event.flags
        let controlSpace = code == 0x31 && flags.contains(.maskControl) && !flags.contains(.maskCommand) && !flags.contains(.maskAlternate) && !flags.contains(.maskShift)
        if controlSpace {
            if type == .keyDown { switchLanguage(swallow: nil) }
            return nil
        }
        if type == .keyDown, functionHeld { functionChord = true }
        return Unmanaged.passUnretained(event)
    }

    deinit {
        stopGlobeTap()
        if ownCursorHidden { NSCursor.unhide() }
    }

    private func point(_ event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        controller?.movePointer(viewX: location.x, viewY: bounds.height - location.y, viewWidth: bounds.width, viewHeight: bounds.height)
    }

    private func button(_ button: UInt8, down: Bool, _ event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        controller?.mouseButton(button, down: down, viewX: location.x, viewY: bounds.height - location.y, viewWidth: bounds.width, viewHeight: bounds.height)
    }
}

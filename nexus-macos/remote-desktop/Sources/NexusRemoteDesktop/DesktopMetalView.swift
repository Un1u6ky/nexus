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
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        return view
    }

    public func updateNSView(_ nsView: DesktopMTKView, context: Context) {
        nsView.controller = controller
        nsView.needsDisplay = true
    }
}

public final class DesktopMTKView: MTKView, MTKViewDelegate {
    public weak var controller: DesktopController?
    private var pipeline: MTLRenderPipelineState?
    private var cache: CVMetalTextureCache?
    private var vertices: MTLBuffer?
    private var commandQueue: MTLCommandQueue?

    public override var acceptsFirstResponder: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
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
        """
        guard let library = try? device.makeLibrary(source: source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "desktopVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "desktopFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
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
        guard let controller, let (buffer, _, _) = controller.latestFrame(), let cache, let drawable = currentDrawable, let pass = currentRenderPassDescriptor, let pipeline, let commandBuffer = commandQueue?.makeCommandBuffer(), let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var textureOut: CVMetalTexture?
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, .bgra8Unorm, width, height, 0, &textureOut)
        guard let textureOut, let texture = CVMetalTextureGetTexture(textureOut) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    public override func mouseMoved(with event: NSEvent) { point(event) }
    public override func mouseDragged(with event: NSEvent) { point(event) }
    public override func mouseDown(with event: NSEvent) { button(0, down: true, event) }
    public override func mouseUp(with event: NSEvent) { button(0, down: false, event) }
    public override func rightMouseDown(with event: NSEvent) { button(1, down: true, event) }
    public override func rightMouseUp(with event: NSEvent) { button(1, down: false, event) }

    public override func scrollWheel(with event: NSEvent) {
        controller?.scroll(Int16(clamping: Int(event.scrollingDeltaY.rounded())))
    }

    public override func keyDown(with event: NSEvent) {
        controller?.key(event.keyCode, down: true)
    }

    public override func keyUp(with event: NSEvent) {
        controller?.key(event.keyCode, down: false)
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

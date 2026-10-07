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
        guard let drawable = currentDrawable, let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
        var kept: [AnyObject] = []
        if let controller, let (buffer, _, _) = controller.latestFrame(), let pass = currentRenderPassDescriptor, let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            draw(buffer, encoder: encoder, kept: &kept)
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

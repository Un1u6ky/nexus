import NexusCore
import CoreVideo
import Metal
import MetalKit
import SwiftUI

public struct CameraPhone: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let platform: DevicePlatform
    public let isTablet: Bool

    public init(id: UUID, name: String, platform: DevicePlatform = .ios, isTablet: Bool = false) {
        self.id = id
        self.name = name
        self.platform = platform
        self.isTablet = isTablet
    }
}

public struct RemoteCameraView: View {
    public var phones: [CameraPhone]
    public var selection: UUID?
    public var connection: String
    public var camera: String
    public var canStart: Bool
    public var canStop: Bool
    public var picture: RemoteCameraPlayback
    public var select: (UUID) -> Void
    public var start: () -> Void
    public var stop: () -> Void
    // The preview is off until asked for. The camera keeps running for apps that use Nexus Camera.
    @State private var preview = false

    public init(
        phones: [CameraPhone],
        selection: UUID?,
        connection: String,
        camera: String,
        canStart: Bool,
        canStop: Bool,
        picture: RemoteCameraPlayback,
        select: @escaping (UUID) -> Void,
        start: @escaping () -> Void,
        stop: @escaping () -> Void
    ) {
        self.phones = phones
        self.selection = selection
        self.connection = connection
        self.camera = camera
        self.canStart = canStart
        self.canStop = canStop
        self.picture = picture
        self.select = select
        self.start = start
        self.stop = stop
    }

    public var body: some View {
        HStack(spacing: 0) {
            Form {
                if phones.count != 1 {
                    Section("Phone") {
                        if phones.isEmpty {
                            Label("No trusted phone is on this network.", systemImage: "iphone.slash")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(phones) { phone in
                                Button {
                                    select(phone.id)
                                } label: {
                                    HStack {
                                        Label {
                                    Text(phone.name)
                                } icon: {
                                    PlatformMark(phone.platform, isTablet: phone.isTablet)
                                        .frame(width: 18, height: 18)
                                        .foregroundStyle(.tint)
                                }
                                        Spacer()
                                        if selection == phone.id {
                                            Image(systemName: "checkmark")
                                                .fontWeight(.semibold)
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Section {
                    LabeledContent("Connection", value: connection)
                    LabeledContent("Camera", value: camera)
                    Toggle("Preview", isOn: $preview)
                        .disabled(!canStop)
                    HStack {
                        Spacer()
                        Button("Stop", action: stop)
                            .disabled(!canStop)
                        Button("Start", systemImage: "video.fill", action: start)
                            .buttonStyle(.borderedProminent)
                            .disabled(!canStart)
                    }
                } header: {
                    Text("Camera")
                } footer: {
                    Text("OBS source: Nexus Camera, 1920×1080, 60 fps")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .frame(width: 320)
            Divider()
            if preview && canStop {
                CameraPicture(playback: picture)
                    .background(Color.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(canStop ? String(localized: "Preview is off") : String(localized: "Camera is off"), systemImage: canStop ? "eye.slash" : "video.slash")
                        .waitingEffect(pulse: true)
                } description: {
                    Text(canStop ? String(localized: "Apps that use Nexus Camera still get the picture.") : String(localized: "Pick a phone and press Start to see a preview."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// The phone camera's live picture, for a page that shows a preview of its own.
public struct CameraPreview: View {
    let playback: RemoteCameraPlayback

    public init(playback: RemoteCameraPlayback) {
        self.playback = playback
    }

    public var body: some View {
        CameraPicture(playback: playback)
            .background(Color.black)
    }
}

private struct CameraPicture: NSViewRepresentable {
    let playback: RemoteCameraPlayback

    func makeNSView(context: Context) -> CameraMTKView {
        let view = CameraMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.playback = playback
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.delegate = view
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        return view
    }

    func updateNSView(_ nsView: CameraMTKView, context: Context) {
        nsView.playback = playback
    }
}

private final class CameraMTKView: MTKView, MTKViewDelegate {
    var playback: RemoteCameraPlayback?
    private var bgraPipeline: MTLRenderPipelineState?
    private var yuvPipeline: MTLRenderPipelineState?
    private var cache: CVMetalTextureCache?
    private var vertices: MTLBuffer?
    private var commandQueue: MTLCommandQueue?

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let device else { return }
        commandQueue = device.makeCommandQueue()
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Vertex { float2 position; float2 uv; };
        struct Raster { float4 position [[position]]; float2 uv; };
        vertex Raster cameraVertex(const device Vertex *vertices [[buffer(0)]], uint id [[vertex_id]]) {
            Raster out;
            out.position = float4(vertices[id].position, 0, 1);
            out.uv = vertices[id].uv;
            return out;
        }
        fragment float4 cameraFragment(Raster in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler sampler(filter::linear);
            return tex.sample(sampler, in.uv);
        }
        fragment float4 cameraFragmentYUV(Raster in [[stage_in]], texture2d<float> yTex [[texture(0)]], texture2d<float> uvTex [[texture(1)]]) {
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
        descriptor.vertexFunction = library.makeFunction(name: "cameraVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "cameraFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        bgraPipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.fragmentFunction = library.makeFunction(name: "cameraFragmentYUV")
        yuvPipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    func draw(in view: MTKView) {
        guard let drawable = currentDrawable, let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
        var kept: [AnyObject] = []
        if let pass = currentRenderPassDescriptor, let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            if let playback, let buffer = playback.latestFrame() {
                fit(buffer)
                draw(buffer, encoder: encoder, kept: &kept)
            }
            encoder.endEncoding()
        }
        commandBuffer.addCompletedHandler { _ in
            withExtendedLifetime(kept) {}
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func fit(_ buffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, drawableSize.height > 0 else { return }
        let frameAspect = Float(width) / Float(height)
        let viewAspect = Float(drawableSize.width / drawableSize.height)
        let scaleX: Float = frameAspect > viewAspect ? 1 : frameAspect / viewAspect
        let scaleY: Float = frameAspect > viewAspect ? viewAspect / frameAspect : 1
        var data: [Float] = [
            -scaleX, -scaleY, 0, 1,
            scaleX, -scaleY, 1, 1,
            -scaleX, scaleY, 0, 0,
            scaleX, scaleY, 1, 0,
        ]
        vertices = device?.makeBuffer(bytes: &data, length: data.count * MemoryLayout<Float>.size)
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
}

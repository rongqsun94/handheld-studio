import CoreGraphics
import Foundation
import Metal

public enum DisplayFilter: String, CaseIterable, Identifiable, Sendable {
    // These strings are persisted in displayFilter preferences from previous versions.
    case sharp = "原像素"
    case smooth = "平滑"
    case lcd = "LCD"

    public var id: Self { self }
}

public struct MetalGameScreen: Sendable {
    /// Top-origin pixel bounds inside the source texture.
    public let source: CGRect
    /// Top-origin point bounds inside the logical view.
    public let destination: CGRect
    public let cornerRadius: Float
    /// When present, the right eye supplies the green and blue channels.
    public let anaglyphRightSource: CGRect?

    public init(source: CGRect, destination: CGRect, cornerRadius: Float = 3, anaglyphRightSource: CGRect? = nil) {
        self.source = source
        self.destination = destination
        self.cornerRadius = cornerRadius
        self.anaglyphRightSource = anaglyphRightSource
    }
}

/// Draws software textures and native Metal leases with the same crop and filtering rules.
public struct MetalGamePipeline {
    public static let shared: Self? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        do {
            return try Self(device: device)
        } catch {
            NSLog("Handheld Studio Metal pipeline: %@", error.localizedDescription)
            return nil
        }
    }()
    public static let destinationFormat = MTLPixelFormat.bgra8Unorm
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    public init?(device: MTLDevice) throws {
        #if os(macOS)
        guard device.hasUnifiedMemory else { return nil }
        #endif
        guard let queue = device.makeCommandQueue() else { return nil }
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "game_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "game_fragment")
        descriptor.colorAttachments[0].pixelFormat = Self.destinationFormat
        self.device = device
        self.queue = queue
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    public func sourceTexture(width: Int, height: Int) -> MTLTexture? {
        // Keep allocations within the maximum framebuffer dimensions accepted by RetroBridge.
        guard (1...8192).contains(width), (1...8192).contains(height) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                   height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        return device.makeTexture(descriptor: descriptor)
    }

    public func upload(_ pixels: Data, stride: Int, to texture: MTLTexture) -> Bool {
        let (rowBytes, rowOverflow) = texture.width.multipliedReportingOverflow(by: 4)
        let (byteCount, imageOverflow) = stride.multipliedReportingOverflow(by: texture.height)
        guard texture.pixelFormat == .rgba8Unorm, texture.storageMode == .shared,
              !rowOverflow, !imageOverflow, stride >= rowBytes, pixels.count >= byteCount else { return false }
        return pixels.withUnsafeBytes { buffer in
            guard let address = buffer.baseAddress else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0,
                            withBytes: address, bytesPerRow: stride)
            return true
        }
    }

    public func encode(source: MTLTexture, screens: [MetalGameScreen], logicalSize: CGSize, filter: DisplayFilter,
                pass: MTLRenderPassDescriptor, submission: MTLCommandBuffer, bottomLeftOrigin: Bool = false) -> Bool {
        func contains(_ region: CGRect) -> Bool {
            region.minX >= 0 && region.minY >= 0 && region.width >= 1 && region.height >= 1 &&
                region.maxX <= CGFloat(source.width) && region.maxY <= CGFloat(source.height)
        }
        guard logicalSize.width.isFinite, logicalSize.width > 0, logicalSize.height.isFinite, logicalSize.height > 0,
              !screens.isEmpty, screens.allSatisfy({ screen in
                  let region = screen.source
                  let viewport = screen.destination
                  let rightEye = screen.anaglyphRightSource.map { contains($0) && $0.size == region.size } ?? true
                  return contains(region) && rightEye
                      && viewport.minX.isFinite && viewport.minY.isFinite && viewport.maxX.isFinite && viewport.maxY.isFinite
                      && viewport.width > 0 && viewport.height > 0 && screen.cornerRadius.isFinite
              }),
              let target = pass.colorAttachments[0].texture,
              let encoder = submission.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let scaleX = Double(target.width) / logicalSize.width
        let scaleY = Double(target.height) / logicalSize.height
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        var flipY: UInt32 = bottomLeftOrigin ? 1 : 0
        encoder.setFragmentBytes(&flipY, length: MemoryLayout.size(ofValue: flipY), index: 2)
        for screen in screens {
            let area = screen.destination
            let crop = screen.source
            encoder.setViewport(MTLViewport(originX: area.minX * scaleX, originY: area.minY * scaleY,
                                           width: area.width * scaleX, height: area.height * scaleY,
                                           znear: 0, zfar: 1))
            var region = SIMD4(Float(crop.minX), Float(crop.minY), Float(crop.width), Float(crop.height))
            var rightEye = screen.anaglyphRightSource.map {
                SIMD4(Float($0.minX), Float($0.minY), Float($0.width), Float($0.height))
            } ?? .zero
            let filterIndex: Float = filter == .lcd ? 2 : filter == .smooth ? 1 : 0
            var options = SIMD4(Float(area.width), Float(area.height), filterIndex, screen.cornerRadius)
            encoder.setFragmentBytes(&region, length: MemoryLayout.size(ofValue: region), index: 0)
            encoder.setFragmentBytes(&options, length: MemoryLayout.size(ofValue: options), index: 1)
            encoder.setFragmentBytes(&rightEye, length: MemoryLayout.size(ofValue: rightEye), index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        return true
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct GameVertex {
        float4 position [[position]];
        float2 uv;
    };

    vertex GameVertex game_vertex(uint id [[vertex_id]]) {
        float2 uv = float2(id & 1, id >> 1);
        return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv};
    }

    static float2 source_uv(float2 vertex_uv, float4 region, float2 size, uint flipY) {
        float2 pixel = clamp(region.xy + vertex_uv * region.zw, region.xy + 0.5, region.xy + region.zw - 0.5);
        float2 uv = pixel / size;
        if (flipY != 0) uv.y = 1 - uv.y;
        return uv;
    }

    fragment float4 game_fragment(GameVertex input [[stage_in]], texture2d<float> image [[texture(0)]],
                                  constant float4 &region [[buffer(0)]], constant float4 &options [[buffer(1)]],
                                  constant uint &flipY [[buffer(2)]], constant float4 &rightEye [[buffer(3)]]) {
        constexpr sampler nearest(filter::nearest);
        constexpr sampler smooth(filter::linear);
        float2 size = float2(image.get_width(), image.get_height());
        float2 uv = source_uv(input.uv, region, size, flipY);
        float3 rgb = options.z == 1 ? image.sample(smooth, uv).rgb : image.sample(nearest, uv).rgb;
        if (rightEye.z > 0) {
            float2 rightUV = source_uv(input.uv, rightEye, size, flipY);
            rgb.gb = options.z == 1 ? image.sample(smooth, rightUV).gb : image.sample(nearest, rightUV).gb;
        }
        float step = options.y / region.w;
        if (options.z == 2 && step >= 2) {
            float y = input.uv.y * options.y;
            float aa = max(0.001, fwidth(y));
            float center = abs(fmod(y + step - 0.325 + step / 2, step) - step / 2);
            rgb *= 1 - 0.26 * (1 - smoothstep(0.325 - aa / 2, 0.325 + aa / 2, center));
        }
        float alpha = 1;
        if (options.w > 0) {
            float2 halfSize = options.xy / 2;
            float radius = min(options.w, min(halfSize.x, halfSize.y));
            float2 edge = abs(input.uv * options.xy - halfSize) - halfSize + radius;
            float distance = length(max(edge, 0.0f)) + min(max(edge.x, edge.y), 0.0f) - radius;
            float aa = max(0.001, fwidth(distance)) / 2;
            alpha = 1 - smoothstep(-aa, aa, distance);
        }
        return float4(rgb * alpha, alpha);
    }
    """
}

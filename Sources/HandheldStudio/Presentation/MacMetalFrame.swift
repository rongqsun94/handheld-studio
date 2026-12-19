import Foundation
import IOSurface
import Metal
import RetroBridge
import StudioCoreSupport

/// Holds the producer's slot until the renderer and its Metal command buffer release it.
final class MacMetalFrame: @unchecked Sendable {
    private enum Lease {
        case vulkan(UnsafeMutableRawPointer)
        case openGL(OpaquePointer)
    }

    let texture: any MTLTexture
    let readyEvent: (any MTLSharedEvent)?
    let readyValue: UInt64
    let sequence: UInt64
    let bottomLeftOrigin: Bool
    private let lease: Lease
    private let performance: EmulationPerformance?

    var width: Int { texture.width }
    var height: Int { texture.height }
    var isOpenGL: Bool {
        if case .openGL = lease { return true }
        return false
    }
    var screenBounds: (top: CGRect, touch: CGRect)? {
        if isOpenGL { return RetroMedia.stackedDSBounds(width: width, height: height) }
        return RetroMedia.stackedThreeDSBounds(width: width, height: height)
    }

    init?(_ frame: RBMetalFrame, performance: EmulationPerformance?) {
        guard let lease = frame.lease else { return nil }
        guard let textureObject = frame.texture, let eventObject = frame.readyEvent,
              let texture = Unmanaged<AnyObject>.fromOpaque(textureObject).takeUnretainedValue() as? any MTLTexture,
              let event = Unmanaged<AnyObject>.fromOpaque(eventObject).takeUnretainedValue() as? any MTLSharedEvent,
              texture.width == frame.width, texture.height == frame.height,
              texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .bgra8Unorm else {
            rb_release_metal_frame(lease)
            return nil
        }
        self.lease = .vulkan(lease)
        self.texture = texture
        readyEvent = event
        readyValue = frame.readyValue
        sequence = frame.sequence
        bottomLeftOrigin = frame.bottomLeftOrigin
        self.performance = performance
    }

    init?(_ frame: RBGLMetalFrame, performance: EmulationPerformance?) {
        guard let lease = frame.lease else { return nil }
        let width = Int(frame.width)
        let height = Int(frame.height)
        guard let surfacePointer = frame.surface, let device = MetalGamePipeline.shared?.device,
              RetroMedia.stackedDSBounds(width: width, height: height) != nil else {
            rb_release_opengl_metal_frame(lease)
            return nil
        }
        let surface = Unmanaged<IOSurface>.fromOpaque(surfacePointer).takeUnretainedValue()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                   height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard IOSurfaceGetWidth(surface) == width, IOSurfaceGetHeight(surface) == height,
              let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
            rb_release_opengl_metal_frame(lease)
            return nil
        }
        self.lease = .openGL(lease)
        self.texture = texture
        readyEvent = nil
        readyValue = 0
        sequence = frame.sequence
        bottomLeftOrigin = frame.bottomLeftOrigin
        self.performance = performance
    }

    deinit {
        switch lease {
        case .vulkan(let lease): rb_release_metal_frame(lease)
        case .openGL(let lease): rb_release_opengl_metal_frame(lease)
        }
    }

    func waitForProducer(on submission: any MTLCommandBuffer) {
        // OpenGL only publishes a lease once its fence has signaled.
        if let readyEvent { submission.encodeWaitForEvent(readyEvent, value: readyValue) }
    }

    /// Copy the IOSurface held by this view, even when the core has already produced a newer frame.
    func copyRaster(from session: OpaquePointer, layout: CPUFrame.Layout = .single) -> MacCoreSession.Frame? {
        let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
        let stride = width * 4
        var pixels = Data(count: height * stride)
        let copied = pixels.withUnsafeMutableBytes { bytes in
            let address = bytes.bindMemory(to: UInt8.self).baseAddress
            switch lease {
            case .vulkan(let lease): return rb_read_retained_metal_frame(session, lease, address, bytes.count)
            case .openGL(let lease): return rb_read_retained_opengl_metal_frame(lease, address, bytes.count)
            }
        }
        guard copied, let raster = RetroMedia.raster(rgba: pixels, width: width, height: height, stride: stride) else { return nil }
        let picture = CPUFrame(raster.image, layout: layout)
        if let start {
            performance?.record(.presentationCopy, since: start)
            performance?.notePresentationCopy(bytes: raster.pixels.count)
        }
        return .init(picture: picture, pixels: raster.pixels, sequence: sequence)
    }

    func notePresentation() { performance?.noteSharedMetalPresentation() }
}

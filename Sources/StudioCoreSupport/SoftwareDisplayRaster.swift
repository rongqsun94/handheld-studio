import CoreGraphics
import Foundation
import RetroBridge

/// Immutable top-origin RGBA pixels. Live frames keep their framebuffer slot leased through `pixels`.
public struct SoftwareDisplayRaster: Sendable {
    public struct Anaglyph: Sendable {
        fileprivate let layout: RB3DSAnaglyphLayout

        public var left: CGRect { Self.bounds(layout.left) }
        public var right: CGRect { Self.bounds(layout.right) }
        public var touch: CGRect { Self.bounds(layout.touch) }
        public var width: Int { Int(layout.width) }
        public var height: Int { Int(layout.height) }

        private static func bounds(_ rect: RBFrameRect) -> CGRect {
            CGRect(x: Int(rect.x), y: Int(rect.y), width: Int(rect.width), height: Int(rect.height))
        }
    }

    let pixels: Data
    public let width: Int
    public let height: Int
    public let stride: Int
    public let sequence: UInt64
    public let anaglyph: Anaglyph?

    /// Acquire the latest frame on the session's owning core context.
    public init?(leasing session: OpaquePointer) {
        guard let lease = rb_acquire_software_frame(session) else { return nil }
        let frame = rb_software_frame(lease)
        guard let source = frame.pixels,
              let byteCount = Self.byteCount(width: Int(frame.width), height: Int(frame.height), stride: frame.stride)
        else {
            rb_release_software_frame(lease)
            return nil
        }
        // Data is only published as a read-only value. Its storage owns the C lease even after the session closes.
        pixels = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: source), count: byteCount,
                      deallocator: .custom { _, _ in rb_release_software_frame(lease) })
        width = Int(frame.width)
        height = Int(frame.height)
        stride = frame.stride
        sequence = frame.sequence
        let layout = rb_software_frame_3ds_anaglyph(lease)
        anaglyph = layout.active ? Anaglyph(layout: layout) : nil
    }

    /// Copy into storage that does not retain the framebuffer lease.
    public func copyForCPU() -> RetroMedia.Raster? {
        if let anaglyph { return copyAnaglyphForCPU(anaglyph) }
        return pixels.withUnsafeBytes { bytes in
            RetroMedia.raster(from: RBFrame(pixels: bytes.bindMemory(to: UInt8.self).baseAddress,
                                            width: UInt32(width), height: UInt32(height),
                                            stride: stride, sequence: sequence))
        }
    }

    private func copyAnaglyphForCPU(_ anaglyph: Anaglyph) -> RetroMedia.Raster? {
        let stride = anaglyph.width * 4
        guard let count = Self.byteCount(width: anaglyph.width, height: anaglyph.height, stride: stride) else { return nil }
        var output = Data(count: count)
        let copied = pixels.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                let frame = RBFrame(pixels: source.bindMemory(to: UInt8.self).baseAddress,
                                    width: UInt32(width), height: UInt32(height), stride: self.stride, sequence: sequence)
                return rb_copy_software_3ds_anaglyph(frame, anaglyph.layout,
                                                      destination.bindMemory(to: UInt8.self).baseAddress, destination.count)
            }
        }
        guard copied else { return nil }
        return RetroMedia.raster(rgba: output, width: anaglyph.width, height: anaglyph.height, stride: stride)
    }

    var image: CGImage? {
        if let anaglyph { return copyAnaglyphForCPU(anaglyph)?.image }
        return RetroMedia.raster(rgba: pixels, width: width, height: height, stride: stride)?.image
    }

    private static func byteCount(width: Int, height: Int, stride: Int) -> Int? {
        let (row, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        let (bytes, frameOverflow) = height.multipliedReportingOverflow(by: stride)
        guard width > 0, height > 0, !rowOverflow, stride >= row, !frameOverflow else { return nil }
        return bytes
    }
}

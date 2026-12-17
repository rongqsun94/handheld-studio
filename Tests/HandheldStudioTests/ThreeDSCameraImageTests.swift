import CoreGraphics
import Foundation
import Testing
@testable import HandheldStudio

struct ThreeDSCameraImageTests {
    @Test
    func cameraFramePreservesTopDownPixelsAndFillsTransparentAreas() throws {
        // An asymmetric source detects flip, channel order, transparency, and framing regressions.
        let sourcePixels = Data([255, 0, 0, 255, 0, 128, 0, 128,
                                 0, 0, 255, 255, 0, 0, 0, 0])
        let provider = try #require(CGDataProvider(data: sourcePixels as CFData))
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let source = try #require(CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: 8, space: sRGB,
                                          bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let frame = try ThreeDSCameraImage(source: source, name: "Camera.png", framing: .fit)
        #expect(frame.preview.width == 640 && frame.preview.height == 480)
        #expect(pixel(frame, x: 5, y: 5) == [255, 255, 255, 255])
        #expect(pixel(frame, x: 220, y: 110) == [255, 0, 0, 255])
        #expect(pixel(frame, x: 420, y: 110) == [127, 255, 127, 255])
        #expect(pixel(frame, x: 220, y: 380) == [0, 0, 255, 255])
        #expect(pixel(frame, x: 420, y: 380) == [255, 255, 255, 255])

        let close = try frame.framed(.close)
        #expect(pixel(close, x: 5, y: 5) == [255, 0, 0, 255])
        #expect(try close.framed(.fit).pixels == frame.pixels)
    }

    private func pixel(_ image: ThreeDSCameraImage, x: Int, y: Int) -> [UInt8] {
        let index = y * ThreeDSCameraImage.stride + x * 4
        return Array(image.pixels[index..<(index + 4)])
    }
}

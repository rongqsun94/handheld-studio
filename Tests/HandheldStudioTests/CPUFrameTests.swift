import CoreGraphics
import StudioCoreSupport
import Testing

struct CPUFrameTests {
    @Test(arguments: [1, 4])
    func cpuFramePreparesDSUpperAndTouchPanes(scale: Int) throws {
        let width = 256 * scale
        let height = 192 * scale
        let source = try canvas(width: width, height: 2 * height) { context in
            paint(context, red, in: CGRect(x: 0, y: height, width: width, height: height))
            paint(context, green, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let frame = CPUFrame(source, layout: .stackedDS)
        let top = try #require(frame.top)
        let touch = try #require(frame.touch)
        #expect(frame.full === source)
        #expect(top.width == width && top.height == height)
        #expect(touch.width == width && touch.height == height)
        try #expect(sample(top, x: 0, y: 0) == red)
        try #expect(sample(touch, x: 0, y: 0) == green)
    }

    @Test(arguments: [400, 800])
    func cpuFrameRemovesLowerScreenPaddingFor3DS(width: Int) throws {
        let source = try canvas(width: width, height: 480) { context in
            paint(context, red, in: CGRect(x: 0, y: 240, width: width, height: 240))
            paint(context, green, in: CGRect(x: (width - 320) / 2, y: 0, width: 320, height: 240))
        }
        let frame = CPUFrame(source, layout: .stackedThreeDS)
        let top = try #require(frame.top)
        let touch = try #require(frame.touch)
        #expect(top.width == width && top.height == 240)
        #expect(touch.width == 320 && touch.height == 240)
        try #expect(sample(top, x: 0, y: 0) == red)
        try #expect(sample(touch, x: 0, y: 0) == green)
        try #expect(sample(touch, x: 319, y: 239) == green)
    }

    @Test func cpuFrameKeepsLinkPlayersInOrderAndRejectsUnexpectedDimensions() throws {
        let source = try canvas(width: 8, height: 3) { context in
            paint(context, red, in: CGRect(x: 0, y: 0, width: 4, height: 3))
            paint(context, green, in: CGRect(x: 4, y: 0, width: 4, height: 3))
        }
        let frame = CPUFrame(source, layout: .sideBySide(width: 4, height: 3))
        try #expect(sample(#require(frame.top), x: 0, y: 0) == red)
        try #expect(sample(#require(frame.touch), x: 0, y: 0) == green)
        for layout: CPUFrame.Layout in [.single, .stackedDS, .sideBySide(width: 3, height: 3)] {
            let unsplit = CPUFrame(source, layout: layout)
            #expect(unsplit.full === source && unsplit.top == nil && unsplit.touch == nil)
        }
    }

    private let red = SIMD4<UInt8>(255, 0, 0, 255)
    private let green = SIMD4<UInt8>(0, 255, 0, 255)
    private let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    private func canvas(width: Int, height: Int, _ draw: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: bitmap))
        draw(context)
        return try #require(context.makeImage())
    }

    private func paint(_ context: CGContext, _ color: SIMD4<UInt8>, in rectangle: CGRect) {
        context.setFillColor(red: CGFloat(color.x) / 255, green: CGFloat(color.y) / 255,
                             blue: CGFloat(color.z) / 255, alpha: 1)
        context.fill(rectangle)
    }

    private func sample(_ image: CGImage, x: Int, y: Int) throws -> SIMD4<UInt8> {
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var channels = SIMD4<UInt8>.zero
        try withUnsafeMutableBytes(of: &channels) { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                 bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: bitmap))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return channels
    }
}

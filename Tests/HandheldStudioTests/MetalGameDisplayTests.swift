import Foundation
import Metal
import RetroBridge
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@Suite
struct MetalGameDisplayTests {
    @Test
    func threeDSMetalPresentationDefaultsToEligibleVulkanScalesAndHonorsOptOut() {
        let automatic = ThreeDSPresentationPreference(environmentValue: nil)
        #expect(automatic.allowsSharedMetal(useVulkan: true, scale: 2, pipelineAvailable: true))
        #expect(automatic.allowsSharedMetal(useVulkan: true, scale: 3, pipelineAvailable: true))
        #expect(!automatic.allowsSharedMetal(useVulkan: true, scale: 1, pipelineAvailable: true))
        #expect(!automatic.allowsSharedMetal(useVulkan: true, scale: 4, pipelineAvailable: true))
        #expect(!automatic.allowsSharedMetal(useVulkan: false, scale: 2, pipelineAvailable: true))
        #expect(!automatic.allowsSharedMetal(useVulkan: true, scale: 2, pipelineAvailable: false))

        let optedOut = ThreeDSPresentationPreference(environmentValue: "0")
        #expect(!optedOut.allowsSharedMetal(useVulkan: true, scale: 2, pipelineAvailable: true))
        #expect(!optedOut.allowsSharedMetal(useVulkan: true, scale: 3, pipelineAvailable: true))
        let expectsDefault = ProcessInfo.processInfo.environment["HANDHELD_METAL_DISPLAY"] != "0"
        #expect(ThreeDSPresentationPreference.processDefault.allowsSharedMetal(
            useVulkan: true, scale: 2, pipelineAvailable: true
        ) == expectsDefault)
        for value in ["1", "", "00", " 0", "unexpected"] {
            let preference = ThreeDSPresentationPreference(environmentValue: value)
            #expect(preference.allowsSharedMetal(useVulkan: true, scale: 2, pipelineAvailable: true))
        }
    }

    @Test
    func videoRasterOwnsOneIndependentRGBXFrame() throws {
        var source = Array(0..<16).map(UInt8.init)
        let raster = try #require(source.withUnsafeBufferPointer { pixels in
            RetroMedia.raster(from: RBFrame(pixels: pixels.baseAddress, width: 2, height: 2, stride: 8, sequence: 1))
        })
        source[0] = 255
        #expect(raster.pixels == Data((0..<16).map(UInt8.init)))
        #expect(raster.image.bytesPerRow == 8)
        #expect(raster.image.dataProvider?.data.map { $0 as Data } == raster.pixels)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.hasUnifiedMemory == true))
    func metalDisplayPresentsBothCropsWithPaddedInputAndTransparentGap() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pipeline = try #require(try MetalGamePipeline(device: device))
        let source = try #require(pipeline.sourceTexture(width: 8, height: 8))
        let stride = 48
        var data = Data(count: stride * 8)
        for y in 0..<8 {
            for x in 0..<8 {
                let offset = y * stride + 4 * x
                data[offset] = UInt8(27 + x * 5)
                data[offset + 1] = UInt8(73 + y * 7)
                data[offset + 2] = UInt8(58 + x + y)
                data[offset + 3] = 138
            }
        }
        try #require(pipeline.upload(data, stride: stride, to: source))

        let screens = [
            MetalGameScreen(source: CGRect(x: 0, y: 0, width: 8, height: 4),
                            destination: CGRect(x: 0, y: 1, width: 8, height: 4), cornerRadius: 0),
            MetalGameScreen(source: CGRect(x: 2, y: 4, width: 4, height: 4),
                            destination: CGRect(x: 10, y: 2, width: 4, height: 4), cornerRadius: 0),
        ]
        let output = try draw(source, screens: screens, width: 15, height: 6, filter: .sharp, pipeline: pipeline)
        for y in 0..<6 {
            for x in 0..<15 {
                let pixel = pixel(in: output, width: 15, x: x, y: y)
                let sample = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if let screen = screens.first(where: { $0.destination.contains(sample) }) {
                    let srcX = x - Int(screen.destination.minX) + Int(screen.source.minX)
                    let srcY = y - Int(screen.destination.minY) + Int(screen.source.minY)
                    let offset = srcY * stride + srcX * 4
                    #expect(pixel == SIMD4(data[offset + 2], data[offset + 1], data[offset], 255))
                } else {
                    #expect(pixel == .zero)
                }
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.hasUnifiedMemory == true))
    func metalDisplayComposesAnaglyphEyesAndPreservesTheTouchScreen() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pipeline = try #require(try MetalGamePipeline(device: device))
        let source = try #require(pipeline.sourceTexture(width: 2, height: 6))
        let stride = 8
        let atlas = Data((0..<48).map { UInt8($0 + 20) })
        try #require(pipeline.upload(atlas, stride: stride, to: source))
        let screens = [
            MetalGameScreen(source: CGRect(x: 0, y: 0, width: 2, height: 2),
                            destination: CGRect(x: 0, y: 0, width: 2, height: 2),
                            cornerRadius: 0, anaglyphRightSource: CGRect(x: 0, y: 2, width: 2, height: 2)),
            MetalGameScreen(source: CGRect(x: 0, y: 4, width: 2, height: 2),
                            destination: CGRect(x: 0, y: 2, width: 2, height: 2), cornerRadius: 0),
        ]
        for filter in [DisplayFilter.sharp, .smooth] {
            let output = try draw(source, screens: screens, width: 2, height: 4, filter: filter, pipeline: pipeline)
            for y in 0..<2 {
                for x in 0..<2 {
                    let left = y * stride + 4 * x
                    let right = left + 2 * stride
                    let touch = left + 4 * stride
                    #expect(pixel(in: output, width: 2, x: x, y: y) ==
                            SIMD4(atlas[right + 2], atlas[right + 1], atlas[left], 255))
                    #expect(pixel(in: output, width: 2, x: x, y: y + 2) ==
                            SIMD4(atlas[touch + 2], atlas[touch + 1], atlas[touch], 255))
                }
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice()?.hasUnifiedMemory == true))
    func smoothFilteringClampsAtTheCropAndLCDKeepsTheRestOfTheLine() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pipeline = try #require(try MetalGamePipeline(device: device))
        let source = try #require(pipeline.sourceTexture(width: 4, height: 2))
        let row: [UInt8] = [255, 0, 0, 255, 48, 120, 150, 255, 208, 120, 150, 255, 255, 0, 0, 255]
        try #require(pipeline.upload(Data(row + row), stride: 16, to: source))
        let screen = MetalGameScreen(source: CGRect(x: 1, y: 0, width: 2, height: 2),
                                     destination: CGRect(x: 0, y: 0, width: 8, height: 8), cornerRadius: 0)
        let smooth = try draw(source, screens: [screen], width: 8, height: 8, filter: .smooth, pipeline: pipeline)
        #expect(pixel(in: smooth, width: 8, x: 0, y: 0) == SIMD4(150, 120, 48, 255))
        #expect(pixel(in: smooth, width: 8, x: 7, y: 7) == SIMD4(150, 120, 208, 255))
        #expect(abs(Int(pixel(in: smooth, width: 8, x: 3, y: 4).z) - 108) <= 1)

        let lcd = try draw(source, screens: [screen], width: 8, height: 8, filter: .lcd, pipeline: pipeline)
        #expect(pixel(in: lcd, width: 8, x: 1, y: 0).y < 120)
        #expect(pixel(in: lcd, width: 8, x: 1, y: 2) == SIMD4(150, 120, 48, 255))
    }

    private func draw(_ source: MTLTexture, screens: [MetalGameScreen], width: Int, height: Int,
                      filter: DisplayFilter, pipeline: MetalGamePipeline) throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalGamePipeline.destinationFormat,
                                                                   width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let target = try #require(pipeline.device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        let command = try #require(pipeline.queue.makeCommandBuffer())
        try #require(pipeline.encode(source: source, screens: screens, logicalSize: CGSize(width: width, height: height),
                                     filter: filter, pass: pass, submission: command))
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    private func pixel(in bytes: [UInt8], width: Int, x: Int, y: Int) -> SIMD4<UInt8> {
        let offset = (y * width + x) * 4
        return SIMD4(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
    }
}

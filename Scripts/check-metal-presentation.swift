import CoreGraphics
import Foundation
import Metal
import RetroBridge

private struct ProbeError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

private struct Region {
    let x, y, width, height: Int
}

private struct Scenario {
    let name: String
    let width, height, touchWidth: Int
    let threeDS: Bool

    var top: Region { Region(x: 0, y: 0, width: width, height: height / 2) }
    var touch: Region { Region(x: (width - touchWidth) / 2, y: height / 2, width: touchWidth, height: height / 2) }
    var rowBytes: Int { width * 4 }
    var byteCount: Int { rowBytes * height }

    func makeFrame() -> Data {
        var frame = Data(count: byteCount)
        frame.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = y * rowBytes + x * 4
                    raw[pixel] = UInt8(truncatingIfNeeded: x * 7 + y * 13)
                    raw[pixel + 1] = UInt8(truncatingIfNeeded: x * 17 + y * 5)
                    raw[pixel + 2] = UInt8(truncatingIfNeeded: x * 3 + y * 19)
                    // The CPU presenter treats the fourth byte as padding.
                    raw[pixel + 3] = UInt8(truncatingIfNeeded: x + y)
                }
            }
        }
        return frame
    }

    func cpuImages(_ frame: Data) throws -> (top: CGImage, touch: CGImage) {
        guard let image = frame.withUnsafeBytes({ raw -> CGImage? in
            let bridgeFrame = RBFrame(pixels: raw.bindMemory(to: UInt8.self).baseAddress,
                                      width: UInt32(width), height: UInt32(height), stride: rowBytes, sequence: 1)
            return RetroMedia.image(from: bridgeFrame)
        }) else { throw ProbeError("CoreGraphics rejected \(name)'s frame.") }

        let screens = threeDS ? RetroMedia.stackedThreeDSScreens(image) : RetroMedia.stackedDSScreens(image)
        guard let screens else { throw ProbeError("CoreGraphics rejected \(name)'s layout.") }
        return screens
    }
}

private struct Stats: Encodable {
    let samples: Int
    let p50MS, p95MS, p99MS, maxMS: Double

    init(_ nanoseconds: [Double]) {
        let sorted = nanoseconds.sorted()
        func percentile(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let rank = Int(ceil(Double(sorted.count) * fraction))
            return sorted[max(0, rank - 1)] / 1_000_000
        }
        samples = sorted.count
        p50MS = percentile(0.50)
        p95MS = percentile(0.95)
        p99MS = percentile(0.99)
        maxMS = (sorted.last ?? 0) / 1_000_000
    }
}

private struct ScenarioReport: Encodable {
    let name: String
    let width, height, sourceBytesPerFrame, verifiedPixels: Int
    let cpuCopyAndCrop: Stats
    let cpuOffscreenWall: Stats
    let metalCPUUpload: Stats
    let metalCPUEncodeAndCommit: Stats
    let metalCPUPrepareAndSubmit: Stats
    let metalSerialWall: Stats
    let metalGPUExecution: Stats
    let metalPipelinedWallMS, metalPipelinedFramesPerSecond: Double
}

private struct Report: Encodable {
    let schemaVersion = 1
    let source = "synthetic-rgbx8-owned-frame-offscreen"
    let device: String
    let unifiedMemory: Bool
    let frames, warmUpFrames, pipelineDepth: Int
    let scenarios: [ScenarioReport]
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private func completed(_ command: MTLCommandBuffer) throws {
    command.waitUntilCompleted()
    guard command.status == .completed else {
        throw ProbeError(command.error?.localizedDescription ?? "Metal did not complete its command buffer.")
    }
}

private func bitmap(_ region: Region, data: UnsafeMutableRawPointer? = nil) throws -> CGContext {
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
    guard let context = CGContext(data: data, width: region.width, height: region.height,
                                  bitsPerComponent: 8, bytesPerRow: region.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format) else {
        throw ProbeError("Could not create a CoreGraphics bitmap.")
    }
    context.setBlendMode(.copy)
    context.interpolationQuality = .none
    return context
}

private func draw(_ image: CGImage, in context: CGContext) {
    context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
}

private struct TextureSet {
    let source: MTLTexture
    let top: MTLTexture
    let touch: MTLTexture

    init(device: MTLDevice, scenario: Scenario) throws {
        func texture(_ width: Int, _ height: Int, usage: MTLTextureUsage) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height,
                                                                       mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = usage
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw ProbeError("Could not allocate a shared RGBA texture on \(device.name).")
            }
            return texture
        }
        source = try texture(scenario.width, scenario.height, usage: .shaderRead)
        top = try texture(scenario.top.width, scenario.top.height, usage: .shaderWrite)
        touch = try texture(scenario.touch.width, scenario.touch.height, usage: .shaderWrite)
    }

    func upload(_ frame: Data, scenario: Scenario) {
        frame.withUnsafeBytes { raw in
            source.replace(region: MTLRegionMake2D(0, 0, scenario.width, scenario.height),
                           mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: scenario.rowBytes)
        }
    }
}

private struct MetalPresenter {
    let queue: MTLCommandQueue
    let pipeline: MTLComputePipelineState

    init(device: MTLDevice) throws {
        let shader = """
        #include <metal_stdlib>
        using namespace metal;

        kernel void present_region(texture2d<float, access::read> source [[texture(0)]],
                                   texture2d<float, access::write> target [[texture(1)]],
                                   constant uint2& origin [[buffer(0)]],
                                   uint2 pixel [[thread_position_in_grid]]) {
            if (pixel.x >= target.get_width() || pixel.y >= target.get_height()) return;
            float3 rgb = source.read(pixel + origin).rgb;
            target.write(float4(rgb, 1.0f), pixel);
        }
        """
        let library = try device.makeLibrary(source: shader, options: nil)
        guard let queue = device.makeCommandQueue(),
              let function = library.makeFunction(name: "present_region") else {
            throw ProbeError("Could not prepare the Metal presentation pipeline.")
        }
        self.queue = queue
        pipeline = try device.makeComputePipelineState(function: function)
    }

    func commit(_ textures: TextureSet, scenario: Scenario) throws -> MTLCommandBuffer {
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw ProbeError("Could not create a Metal presentation command.")
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(textures.source, index: 0)
        let width = pipeline.threadExecutionWidth
        let threads = MTLSize(width: width, height: max(1, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1)
        for (region, target) in [(scenario.top, textures.top), (scenario.touch, textures.touch)] {
            var origin = SIMD2(UInt32(region.x), UInt32(region.y))
            encoder.setTexture(target, index: 1)
            encoder.setBytes(&origin, length: MemoryLayout.size(ofValue: origin), index: 0)
            encoder.dispatchThreads(MTLSize(width: region.width, height: region.height, depth: 1),
                                    threadsPerThreadgroup: threads)
        }
        encoder.endEncoding()
        command.commit()
        return command
    }
}

private func verify(_ image: CGImage, texture: MTLTexture, frame: Data, scenario: Scenario, region: Region) throws -> Int {
    guard image.width == region.width, image.height == region.height,
          texture.width == region.width, texture.height == region.height else {
        throw ProbeError("\(scenario.name) has incorrect screen dimensions.")
    }
    let stride = region.width * 4
    var cpu = [UInt8](repeating: 0, count: stride * region.height)
    var gpu = cpu
    try cpu.withUnsafeMutableBytes { raw in
        draw(image, in: try bitmap(region, data: raw.baseAddress))
    }
    gpu.withUnsafeMutableBytes { raw in
        texture.getBytes(raw.baseAddress!, bytesPerRow: stride,
                         from: MTLRegionMake2D(0, 0, region.width, region.height), mipmapLevel: 0)
    }

    return try frame.withUnsafeBytes { raw in
        let source = raw.bindMemory(to: UInt8.self)
        for y in 0..<region.height {
            for x in 0..<region.width {
                let index = y * stride + x * 4
                let original = (y + region.y) * scenario.rowBytes + (x + region.x) * 4
                for channel in 0..<3 where cpu[index + channel] != source[original + channel] ||
                    gpu[index + channel] != source[original + channel] {
                    throw ProbeError("\(scenario.name) pixel mismatch at \(x),\(y), channel \(channel) in screen starting at \(region.x),\(region.y).")
                }
                guard gpu[index + 3] == 255 else { throw ProbeError("\(scenario.name) produced a non-opaque pixel.") }
            }
        }
        return region.width * region.height
    }
}

private func measure(_ scenario: Scenario, device: MTLDevice, presenter: MetalPresenter, frames: Int,
                     warmUp: Int, pipelineDepth: Int) throws -> ScenarioReport {
    let frame = scenario.makeFrame()
    let textures = try TextureSet(device: device, scenario: scenario)

    // GPU readback and the CPU bitmap draw are only a correctness check.
    let cpu = try scenario.cpuImages(frame)
    textures.upload(frame, scenario: scenario)
    try completed(presenter.commit(textures, scenario: scenario))
    let verified = try verify(cpu.top, texture: textures.top, frame: frame, scenario: scenario, region: scenario.top) +
        verify(cpu.touch, texture: textures.touch, frame: frame, scenario: scenario, region: scenario.touch)

    var cpuPrep: [Double] = []
    var cpuOffscreen: [Double] = []
    var upload: [Double] = []
    var encode: [Double] = []
    var submit: [Double] = []
    var wall: [Double] = []
    var gpu: [Double] = []
    let cpuTop = try bitmap(scenario.top)
    let cpuTouch = try bitmap(scenario.touch)
    for iteration in 0..<(frames + warmUp) {
        try autoreleasepool {
            let start = now()
            let images = try scenario.cpuImages(frame)
            let prepared = now()
            draw(images.top, in: cpuTop)
            draw(images.touch, in: cpuTouch)
            let finish = now()
            guard iteration >= warmUp else { return }
            cpuPrep.append(Double(prepared - start))
            cpuOffscreen.append(Double(finish - start))
        }
    }
    for iteration in 0..<(frames + warmUp) {
        try autoreleasepool {
            let start = now()
            textures.upload(frame, scenario: scenario)
            let uploaded = now()
            let command = try presenter.commit(textures, scenario: scenario)
            let submitted = now()
            try completed(command)
            let finish = now()
            guard iteration >= warmUp else { return }
            upload.append(Double(uploaded - start))
            encode.append(Double(submitted - uploaded))
            submit.append(Double(submitted - start))
            wall.append(Double(finish - start))
            if command.gpuStartTime > 0, command.gpuEndTime > command.gpuStartTime {
                gpu.append((command.gpuEndTime - command.gpuStartTime) * 1_000_000_000)
            }
        }
    }

    let slots = try (0..<pipelineDepth).map { _ in try TextureSet(device: device, scenario: scenario) }
    func pipeline(_ count: Int) throws {
        var pending = [MTLCommandBuffer?](repeating: nil, count: slots.count)
        for iteration in 0..<count {
            try autoreleasepool {
                let slot = iteration % slots.count
                if let command = pending[slot] { try completed(command) }
                slots[slot].upload(frame, scenario: scenario)
                pending[slot] = try presenter.commit(slots[slot], scenario: scenario)
            }
        }
        for case let command? in pending { try completed(command) }
    }
    try pipeline(warmUp)
    let start = now()
    try pipeline(frames)
    let elapsed = Double(now() - start) / 1_000_000
    return ScenarioReport(name: scenario.name, width: scenario.width, height: scenario.height,
                          sourceBytesPerFrame: scenario.byteCount, verifiedPixels: verified,
                          cpuCopyAndCrop: Stats(cpuPrep), cpuOffscreenWall: Stats(cpuOffscreen),
                          metalCPUUpload: Stats(upload), metalCPUEncodeAndCommit: Stats(encode),
                          metalCPUPrepareAndSubmit: Stats(submit), metalSerialWall: Stats(wall),
                          metalGPUExecution: Stats(gpu), metalPipelinedWallMS: elapsed,
                          metalPipelinedFramesPerSecond: Double(frames) * 1000 / elapsed)
}

@main
private enum MetalPresentationCheck {
    static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("Metal presentation check failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, let frames = Int(arguments[1]), (1...20_000).contains(frames),
              let warmUp = Int(arguments[2]), (0...2_000).contains(warmUp) else {
            throw ProbeError("Provide 1–20,000 measured frames and 0–2,000 warm-up frames.")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw ProbeError("No Metal device is available.") }
        let presenter = try MetalPresenter(device: device)
        let pipelineDepth = 3
        let scenarios = [
            Scenario(name: "DS native", width: 256, height: 384, touchWidth: 256, threeDS: false),
            Scenario(name: "3DS 3×", width: 1200, height: 1440, touchWidth: 960, threeDS: true)
        ]
        let results = try scenarios.map {
            try measure($0, device: device, presenter: presenter, frames: frames, warmUp: warmUp, pipelineDepth: pipelineDepth)
        }
        let report = Report(device: device.name, unifiedMemory: device.hasUnifiedMemory, frames: frames,
                            warmUpFrames: warmUp, pipelineDepth: pipelineDepth, scenarios: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        FileHandle.standardOutput.write(try encoder.encode(report))
        print()
    }
}

import CoreGraphics
import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

private let stereoROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-stereo-fixture/stereo.3dsx")
private let cubeROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-vulkan-qa/cube.cxi")
private let cubePack = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-textures-qa/pack", directoryHint: .isDirectory)

extension RuntimeTests {
    @Test(.enabled(if: StudioPaths().threeDSVulkanRenderer() != nil &&
                   FileManager.default.fileExists(atPath: cubeROM.path) &&
                   FileManager.default.fileExists(atPath: cubePack.appending(path: "pack.json").path)))
    @MainActor
    func azaharTexturePackStartsAtNativeScaleAndCanBeDisabled() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-texture-pack-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cubeROM]))
        let pack = try #require(ThreeDSTexturePack(for: game, paths: paths))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        try pack.install(from: cubePack)
        try runtime.open(game)
        #expect(runtime.threeDSResolution == .native)
        #expect(runtime.threeDSTexturePackActive)
        #expect(throws: StudioError.self) { try pack.remove() }
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { $0.hasReplacementColors }
        try runtime.close()

        try library.setThreeDSTexturePackEnabled(false, for: game)
        let reopened = Library(paths: paths)
        try runtime.open(#require(reopened.selection))
        #expect(!runtime.threeDSTexturePackActive)
        #expect(pack.installedDirectory != nil)
        let fallback = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { _ in true }
        #expect(!fallback.hasReplacementColors)
        try runtime.close()

        try reopened.setThreeDSTexturePackEnabled(true, for: game)
        let installed = try #require(pack.installedDirectory)
        try Data("{}".utf8).write(to: installed.appending(path: "pack.json"), options: .atomic)
        try runtime.open(#require(reopened.selection))
        #expect(!runtime.threeDSTexturePackActive)
        #expect(runtime.status == "材质包有损坏或配置无效，本次未启用。")
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) { _ in true }
    }

    @Test(.enabled(if: StudioPaths().threeDSVulkanRenderer() != nil &&
                   FileManager.default.fileExists(atPath: stereoROM.path)))
    @MainActor
    func azaharVulkanRendersBothEyesAndRestoresTouchAcrossRenderers() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-vulkan-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let imported = try #require(try library.insert([stereoROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        try library.setThreeDSResolution(.double, for: imported)
        try runtime.open(#require(library.selection))
        #expect(runtime.threeDSResolution == .double)
        #expect(runtime.supportsSnapshots)
        _ = try await waitFor3DSFrame(runtime, width: 800, scale: 2) { $0.hasSubpixelCircleEdge(scale: 2) }

        runtime.setTouch(CGPoint(x: 67.5, y: 77.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 800, scale: 2) {
            $0.hasTouch(x: 67, y: 77, scale: 2)
        }
        runtime.setTouch(nil, size: .zero)
        try runtime.saveSnapshot(1)
        try runtime.close()

        try library.setThreeDSResolution(.triple, for: imported)
        try runtime.open(#require(library.selection))
        #expect(runtime.threeDSResolution == .triple)
        _ = try await waitFor3DSFrame(runtime, width: 1200, scale: 3) { $0.hasSubpixelCircleEdge(scale: 3) }
        try runtime.loadSnapshot(1)
        _ = try await waitFor3DSFrame(runtime, width: 1200, scale: 3) {
            $0.hasTouch(x: 67, y: 77, scale: 3)
        }

        #expect(runtime.supportsThreeDSStereo)
        runtime.setThreeDSStereo(.init(mode: .sideBySide, depth: 100))
        let stereo = try await waitFor3DSFrame(runtime, width: 2400, scale: 3) {
            $0.pixel(x: 146 * 3, y: 104 * 3).red > 215 &&
                $0.pixel(x: (400 + 254) * 3, y: 104 * 3).red > 215
        }
        #expect(stereo.pixel(x: (400 + 146) * 3, y: 104 * 3).red < 90)
        runtime.setTouch(CGPoint(x: 235.5, y: 165.5), size: CGSize(width: 320, height: 240))
        _ = try await waitFor3DSFrame(runtime, width: 2400, scale: 3) {
            $0.hasTouch(x: 235, y: 165, scale: 3)
        }
        runtime.setTouch(nil, size: .zero)
        try runtime.saveSnapshot(2)
        try runtime.close()

        try library.setThreeDSResolution(.native, for: imported)
        try runtime.open(#require(library.selection))
        #expect(runtime.threeDSResolution == .native)
        try runtime.loadSnapshot(2)
        _ = try await waitFor3DSFrame(runtime, width: 400, scale: 1) {
            $0.hasTouch(x: 235, y: 165, scale: 1)
        }
    }

    @MainActor
    private func waitFor3DSFrame(_ runtime: Runtime, width: Int, scale: Int,
                                 where matches: (VulkanPicture) -> Bool) async throws -> VulkanPicture {
        for _ in 0..<50 {
            if let frame = runtime.video.frame, frame.full.width == width, frame.full.height == 480 * scale,
               frame.top?.width == width, frame.top?.height == 240 * scale,
               frame.touch?.width == 320 * scale, frame.touch?.height == 240 * scale,
               let picture = VulkanPicture(frame.full), matches(picture) {
                return picture
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw StudioError("The Vulkan sample did not render the expected \(width)×\(480 * scale) frame. \(runtime.status ?? "")")
    }
}

private struct VulkanPicture {
    let width: Int
    let stride: Int
    let bytes: Data

    init?(_ image: CGImage) {
        guard let data = image.dataProvider?.data else { return nil }
        width = image.width
        stride = image.bytesPerRow
        bytes = data as Data
    }

    func pixel(x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8) {
        let start = y * stride + 4 * x
        return (bytes[start], bytes[start + 1], bytes[start + 2])
    }

    func hasTouch(x: Int, y: Int, scale: Int) -> Bool {
        let point = pixel(x: (width - 320 * scale) / 2 + x * scale + scale / 2,
                          y: (240 + y) * scale + scale / 2)
        return abs(Int(point.red) - 80) <= 3 && abs(Int(point.green) - 217) <= 3 && abs(Int(point.blue) - 150) <= 3
    }

    var hasReplacementColors: Bool {
        var magenta = 0
        var cyan = 0
        for y in Swift.stride(from: 0, to: 240, by: 4) {
            for x in Swift.stride(from: 0, to: width, by: 4) {
                let color = pixel(x: x, y: y)
                if color.red > 215 && color.green < 37 && (171...252).contains(color.blue) { magenta += 1 }
                if color.red < 37 && color.green > 180 && color.blue > 210 { cyan += 1 }
            }
        }
        return magenta > 50 && cyan > 50
    }

    func hasSubpixelCircleEdge(scale: Int) -> Bool {
        for y in 34..<82 {
            for x in 174..<226 {
                var background = false
                var circle = false
                for row in 0..<scale {
                    for column in 0..<scale {
                        let value = pixel(x: x * scale + column, y: y * scale + row).red
                        if (18...22).contains(value) { background = true }
                        if (113...117).contains(value) { circle = true }
                    }
                }
                if background && circle { return true }
            }
        }
        return false
    }
}

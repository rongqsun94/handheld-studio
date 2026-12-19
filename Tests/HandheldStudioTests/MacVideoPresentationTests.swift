import Combine
import CoreGraphics
import Foundation
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@Test @MainActor
func videoFrameChangesStayOnThePlayerSurface() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let runtime = Runtime(paths: StudioPaths(data: folder))
    let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                         bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    var runtimeChanges = 0
    var frameChanges = 0
    let runtimeObservation = runtime.objectWillChange.sink { _ in runtimeChanges += 1 }
    let frameObservation = runtime.video.$frame.dropFirst().sink { _ in frameChanges += 1 }
    defer {
        runtimeObservation.cancel()
        frameObservation.cancel()
    }

    let picture = CPUFrame(image, layout: .single)
    runtime.video.presentRaster(picture)
    runtime.video.presentRaster(picture)
    #expect(runtime.video.frame?.width == 2)
    #expect(frameChanges == 2)
    #expect(runtimeChanges == 0)

    runtime.video.updateDirectMetal(true)
    #expect(runtime.directMetalEnabled)
    #expect(runtimeChanges == 1)
    #expect(frameChanges == 2)
}

@Test @MainActor
func macCPURendersBothDSScreensOnLaunchAndPausedSnapshotRestore() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-cpu-ds-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let paths = StudioPaths(data: folder)
    let library = Library(paths: paths)
    let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/quina.nds")
    let game = try #require(try library.insert([rom]))
    let runtime = Runtime(paths: paths, threeDSPresentation: .raster)
    runtime.muted = true
    defer { runtime.terminate() }
    try await runtime.openInBackground(game)
    try await waitForMacCoreTestCondition("The DS core did not publish its CPU panes") {
        runtime.video.frame?.top != nil && runtime.video.frame?.touch != nil
    }
    #expect(!runtime.softwareMetalEnabled && !runtime.directMetalEnabled)
    runtime.togglePause()
    try await runtime.saveSnapshot(1)
    let playbackFrame = try #require(runtime.video.frame)
    #expect(playbackFrame.pixels != nil)
    try await runtime.loadSnapshot(1)
    let preview = try #require(runtime.video.frame)
    #expect(runtime.paused && preview !== playbackFrame && preview.pixels == nil)
    #expect(preview.top?.width == 256 && preview.top?.height == 192)
    #expect(preview.touch?.width == 256 && preview.touch?.height == 192)
}

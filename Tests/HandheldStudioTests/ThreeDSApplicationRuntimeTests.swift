import Foundation
import ImageIO
import ModernPlatforms
import ROMCatalog
import Testing
@testable import HandheldStudio

private let packageFixtures = [
    ".build/fixtures/minesweeper.cia",
    ".build/azahar-compressed-fixture/minesweeper.zcia",
].map {
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: $0)
}.filter { FileManager.default.fileExists(atPath: $0.path) }

extension RuntimeTests {
    @Test(arguments: packageFixtures, [false, true])
    @MainActor
    func installedThreeDSApplicationsSurviveMovingPackageAndReopen(_ fixture: URL, inZIP: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "cia-runtime-\(UUID())")
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let source: URL
        if inZIP {
            let archive = try ZIPImportFixture()
            defer { try? files.removeItem(at: archive.root) }
            let zip = try archive.storedZIP("3DS Game.zip", entries: [
                .init(name: "Games/\(fixture.lastPathComponent)", payload: Data(contentsOf: fixture))
            ])
            source = directory.appending(path: zip.lastPathComponent)
            try files.moveItem(at: zip, to: source)
        } else {
            source = directory.appending(path: fixture.lastPathComponent)
            try files.copyItem(at: fixture, to: source)
        }
        let paths = StudioPaths(data: directory.appending(path: "Studio"))
        let library = Library(paths: paths)
        let imports = try await library.importFiles([source])
        let game = try #require(imports.first)
        #expect(try Data(contentsOf: game.url) == Data(contentsOf: fixture))
        #expect(game.threeDSBaseTitleID == 0x000400000032E500)
        let wireless = try await library.prepareThreeDSWirelessProgram(game)
        let installed = wireless.game
        let record = try #require(installed.threeDSInstalledApplication)
        let sdCard = paths.azaharBuiltInSDCard(for: installed)
        let program = try record.program(in: sdCard)
        #expect(record.titleID == 0x000400000032E500)
        #expect(program.path.hasPrefix(sdCard.path + "/Nintendo 3DS/"))
        #expect(program.pathExtension == "app")
        #expect(wireless.program == program)
        #expect(try ModernLauncher.launchArguments(for: wireless.program, engine: .azahar) == [program.path])
        #expect(ROMPlatform.fromExtension(program.pathExtension) == nil)

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        let expectedResolution: AzaharVulkanResolution = paths.threeDSVulkanRenderer() == nil ? .native : .double
        let expectedPresentation: InstalledPresentation
        if expectedResolution == .native || ProcessInfo.processInfo.environment["HANDHELD_METAL_DISPLAY"] == "0" {
            expectedPresentation = .raster
        } else if verifiesSharedMetal && MetalGameDisplay.isAvailable {
            expectedPresentation = .metal
        } else {
            expectedPresentation = .automatic
        }
        try await runtime.openInBackground(installed)
        #expect(runtime.threeDSResolution == expectedResolution)
        let scale = expectedResolution.rawValue
        try await waitForInstalledApplication(runtime, scale: scale, presentation: expectedPresentation)
        let screenshot = directory.appending(path: "installed-minesweeper.png")
        try await runtime.screenshot(to: screenshot, sessionID: #require(runtime.snapshotSessionIdentity))
        let imageSource = try #require(CGImageSourceCreateWithURL(screenshot as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        #expect(image.width == 400 * scale && image.height == 480 * scale)
        try await runtime.saveSnapshot(1)
        try await runtime.closeInBackground()

        try files.moveItem(at: source, to: directory.appending(path: "moved.\(source.pathExtension)"))
        if inZIP {
            #expect(try Data(contentsOf: game.url) == Data(contentsOf: fixture))
        }
        let reopened = Library(paths: paths)
        let selected = try #require(reopened.selection)
        #expect(selected.id == game.id)
        let reopenedWireless = try await reopened.prepareThreeDSWirelessProgram(selected)
        let restored = reopenedWireless.game
        #expect(reopenedWireless.program == program)
        #expect(restored.threeDSInstalledApplication == record)
        try await runtime.openInBackground(restored)
        try await waitForInstalledApplication(runtime, scale: scale, presentation: expectedPresentation)
        try await runtime.loadSnapshot(1)
        let restoredAt = runtime.completedCoreFrames
        try await waitForMacCoreTestCondition("Installed Minesweeper did not resume after restoring its snapshot",
                                              timeout: .seconds(5)) {
            runtime.completedCoreFrames >= restoredAt + 2
        }
        try await waitForInstalledApplication(runtime, scale: scale, presentation: expectedPresentation)
        try await runtime.closeInBackground()

        let modification = try FileHandle(forUpdating: program)
        try modification.seek(toOffset: 0x3000)
        let first = try #require(try modification.read(upToCount: 1)?.first)
        try modification.seek(toOffset: 0x3000)
        try modification.write(contentsOf: Data([first ^ 1]))
        try modification.close()
        await #expect(throws: MacLaunchError.installedThreeDSProgramMismatch) {
            try await runtime.openInBackground(restored)
        }
        await #expect(throws: MacLaunchError.installedThreeDSProgramMismatch) {
            try await reopened.prepareThreeDSWirelessProgram(restored)
        }
    }

    private enum InstalledPresentation: Equatable {
        case automatic, raster, metal
    }

    @MainActor
    private func waitForInstalledApplication(_ runtime: Runtime, scale: Int, presentation: InstalledPresentation) async throws {
        for _ in 0..<50 {
            if runtime.framesPerSecond > 0 {
                if presentation != .raster, let frame = runtime.video.metalFrame,
                   frame.width == 400 * scale, frame.height == 480 * scale, frame.readyValue > 0 { return }
                if presentation != .metal, runtime.video.metalFrame == nil, let frame = runtime.video.frame,
                   frame.width == 400 * scale, frame.height == 480 * scale,
                   frame.top?.width == 400 * scale, frame.top?.height == 240 * scale,
                   frame.touch?.width == 320 * scale, frame.touch?.height == 240 * scale { return }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw StudioError("The installed Minesweeper demo did not render at \(scale)× with \(presentation) presentation.")
    }
}

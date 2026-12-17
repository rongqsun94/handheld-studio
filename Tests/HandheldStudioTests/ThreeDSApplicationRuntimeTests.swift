import Foundation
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
        defer { try? runtime.close() }
        let expectedResolution: AzaharVulkanResolution = paths.threeDSVulkanRenderer() == nil ? .native : .double
        try runtime.open(installed)
        #expect(runtime.threeDSResolution == expectedResolution)
        try await waitForInstalledApplication(runtime, scale: expectedResolution.rawValue)
        try runtime.saveSnapshot(1)
        try runtime.close()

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
        try runtime.open(restored)
        try await waitForInstalledApplication(runtime, scale: expectedResolution.rawValue)
        try runtime.loadSnapshot(1)
        try runtime.close()

        let modification = try FileHandle(forUpdating: program)
        try modification.seek(toOffset: 0x3000)
        let first = try #require(try modification.read(upToCount: 1)?.first)
        try modification.seek(toOffset: 0x3000)
        try modification.write(contentsOf: Data([first ^ 1]))
        try modification.close()
        #expect(throws: StudioError.self) { try runtime.open(restored) }
        await #expect(throws: StudioError.self) { try await reopened.prepareThreeDSWirelessProgram(restored) }
    }

    @MainActor
    private func waitForInstalledApplication(_ runtime: Runtime, scale: Int) async throws {
        for _ in 0..<50 {
            if let frame = runtime.video.frame, frame.full.width == 400 * scale, frame.full.height == 480 * scale,
               frame.touch != nil, runtime.framesPerSecond > 0 { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw StudioError("The installed Minesweeper demo did not render a running 3DS game.")
    }
}

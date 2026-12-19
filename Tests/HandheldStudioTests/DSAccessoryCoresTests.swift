import Darwin
import Foundation
import ROMCatalog
import Testing
@testable import HandheldStudio

private let downloadPlayFixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/fixtures/ds-download-play", directoryHint: .isDirectory)

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: downloadPlayFixtures.appending(path: "host-probe.nds").path) &&
                   DSAccessoryCores(paths: StudioPaths())[.downloadPlay]?.lastPathComponent == ROMPlatform.dsUnifiedCore),
          arguments: [1, 2])
    @MainActor
    func macRuntimeUsesUnifiedDSCoreForDownloadPlay(role: Int) async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-ds-boot-mode-\(UUID())", directoryHint: .isDirectory)
        let saves = folder.appending(path: "Player \(role)", directoryHint: .isDirectory)
        let system = saves.appending(path: "System", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: saves, withIntermediateDirectories: true)
        try files.copyItem(at: downloadPlayFixtures.appending(path: "system"), to: system)
        let fixtureName = role == 1 ? "host-probe" : "slot1-probe"
        let seedURL = downloadPlayFixtures.appending(path: "\(fixtureName).sav")
        let seed = try Data(contentsOf: seedURL)
        let save = saves.appending(path: "Game.sav")
        try seed.write(to: save)
        let paths = StudioPaths(data: folder.appending(path: "Library"))
        let library = Library(paths: paths)
        var game = try #require(try library.insert([downloadPlayFixtures.appending(path: "\(fixtureName).nds")]))
        game.preferredDSResolution = DSResolution.triple.rawValue
        let player = DSLinkPlayer(role: role, game: game, saves: saves, system: system, room: folder,
                                  owner: getpid(), downloadPlay: true)
        let launch = MacGameLaunch(game: game, paths: paths, link: nil, printer: false, dsLink: player,
                                   pocketWalker: nil, retainedGBSaveLock: nil)
        let selection = try launch.preflight()
        #expect(selection.dsAccessoryCore?.lastPathComponent == ROMPlatform.dsUnifiedCore)
        #expect(selection.resolution == .native)
        let access = try SaveProfileAccess(saves)
        defer { withExtendedLifetime(access) {} }
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game, dsLink: player)
        #expect(runtime.dsLinkRole == role && runtime.dsLinkBatterySize == seed.count)
        #expect(runtime.currentSaveDirectory == saves)
        #expect(runtime.dsResolution == .native && !runtime.supportsSnapshots && !runtime.supportsInputReplay)
        try await waitForMacCoreTestCondition("The Download Play diagnostic did not get fifty frames",
                                              timeout: .seconds(8)) { runtime.completedCoreFrames >= 50 }
        #expect(runtime.video.frame?.full?.width == 256 && runtime.video.frame?.full?.height == 384)
        try await runtime.closeInBackground()
        var expected = seed
        if role == 2 { expected[0x65433] = 0x5e }
        #expect(try Data(contentsOf: save) == expected)
        #expect(try Data(contentsOf: seedURL) == seed)
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test @MainActor
    func cartridgePatchCreatesAnIndependentPlayableGame() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-patched-game-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let fixture = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/dmg-acid2.gb")
        let original = folder.appending(path: "DMG Acid2.gb")
        try files.copyItem(at: fixture, to: original)
        let originalBytes = try Data(contentsOf: original)
        #expect(originalBytes[0x485D] == 0xE4)
        let paths = StudioPaths(data: folder.appending(path: "Library"))
        let library = Library(paths: paths)
        let game = try #require(try library.insert([original]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(game)
        runtime.togglePause()
        for _ in 0..<180 { runtime.advanceOneFrame() }
        let normalImage = try #require(runtime.video.frame?.full?.dataProvider?.data) as Data
        try await runtime.saveSnapshot(1)
        let normalSlot = paths.gameDirectory(game).appending(path: "Slot 1.state")
        let normalState = try Data(contentsOf: normalSlot)
        try await runtime.closeInBackground()

        let patch = folder.appending(path: "Palette invert.ips")
        let duplicate = folder.appending(path: "Renamed palette.ips")
        let patchBytes = Data("PATCH".utf8) + Data([0, 0x48, 0x5D, 0, 1, 0x1B]) + Data("EOF".utf8)
        try patchBytes.write(to: patch)
        try patchBytes.write(to: duplicate)
        let variant = try await library.applyCartridgePatch(patch, to: game)
        let repeated = try await library.applyCartridgePatch(duplicate, to: game)
        #expect(library.games.count == 2)
        #expect(variant.id != game.id && variant.id == repeated.id)
        #expect(variant.title == "DMG Acid2（Palette invert）")
        #expect(try Data(contentsOf: patch) == patchBytes)
        #expect(try Data(contentsOf: original) == originalBytes)
        var expected = originalBytes
        expected[0x485D] = 0x1B
        #expect(try Data(contentsOf: variant.url) == expected)
        try files.removeItem(at: patch)
        try files.removeItem(at: duplicate)

        let reopened = Library(paths: paths)
        let restored = try #require(reopened.games.first(where: { $0.id == variant.id }))
        #expect(restored.title == variant.title)
        try await runtime.openInBackground(restored)
        #expect(runtime.slots.isEmpty)
        runtime.togglePause()
        for _ in 0..<180 { runtime.advanceOneFrame() }
        let patchedImage = try #require(runtime.video.frame?.full?.dataProvider?.data) as Data
        #expect(patchedImage.count == normalImage.count && patchedImage != normalImage)
        try await runtime.saveSnapshot(1)
        #expect(try Data(contentsOf: normalSlot) == normalState)
        #expect(files.fileExists(atPath: paths.gameDirectory(variant).appending(path: "Slot 1.state").path))
    }
}

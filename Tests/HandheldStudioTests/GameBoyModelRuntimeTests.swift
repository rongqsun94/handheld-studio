import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test @MainActor
    func gameBoyModelsKeepSuperGameBoySnapshotsAndReplaysSeparate() async throws {
        let folder = try gameBoyModelTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let original = try #require(try library.insert([gameBoyModelROM("libbet.gb")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(original)
        #expect(runtime.gameBoyModel == .automatic)
        runtime.togglePause()
        advanceGameBoyModel(runtime, frames: 180)
        try expectGameBoyCanvas(runtime, width: 160, height: 144)
        try await runtime.saveSnapshot(1)
        let legacySlot = paths.gameDirectory(original).appending(path: "Slot 1.state")
        let legacyState = try Data(contentsOf: legacySlot)
        try await runtime.closeInBackground()

        try library.setGameBoyModel(.superGameBoy, for: original)
        let reopened = Library(paths: paths)
        let bordered = try #require(reopened.selection)
        #expect(bordered.id == original.id)
        #expect(bordered.gameBoyModel == .superGameBoy)
        try await runtime.openInBackground(bordered)
        #expect(runtime.gameBoyModel == .superGameBoy)
        #expect(runtime.slots.isEmpty)
        runtime.togglePause()
        // Libbet spends its initial SGB frames transferring graphics before accepting START.
        advanceGameBoyModel(runtime, frames: 450)
        pressGameBoyModel(.start, on: runtime, wait: 45)
        try expectGameBoyCanvas(runtime, width: 256, height: 224)
        try await runtime.saveSnapshot(1)
        let beforeInput = try gameBoyPictureDigest(runtime)

        let replay = folder.appending(path: "Super Game Boy.hhreplay")
        try await runtime.startInputRecordingInBackground(to: replay)
        pressGameBoyModel(.a, on: runtime, wait: 45)
        try await runtime.stopInputRecordingInBackground()
        let afterInput = try gameBoyPictureDigest(runtime)
        #expect(afterInput != beforeInput)
        try await runtime.closeInBackground()

        try reopened.setGameBoyModel(.superGameBoyWithoutBorder, for: original)
        try await runtime.openInBackground(#require(reopened.selection))
        #expect(runtime.gameBoyModel == .superGameBoyWithoutBorder)
        #expect(runtime.slots.isEmpty)
        runtime.togglePause()
        advanceGameBoyModel(runtime, frames: 180)
        try expectGameBoyCanvas(runtime, width: 160, height: 144)
        await #expect(throws: (any Error).self) { try await runtime.playInputReplayInBackground(from: replay) }
        #expect(runtime.inputReplayMode == .idle)
        try await runtime.closeInBackground()

        try reopened.setGameBoyModel(.superGameBoy, for: original)
        try await runtime.openInBackground(#require(reopened.selection))
        #expect(runtime.slots.map(\.id) == [1])
        runtime.togglePause()
        try await runtime.loadSnapshot(1)
        pressGameBoyModel(.a, on: runtime, wait: 45)
        try expectGameBoyCanvas(runtime, width: 256, height: 224)
        #expect(try gameBoyPictureDigest(runtime) == afterInput)
        try await runtime.closeInBackground()

        try reopened.setGameBoyModel(.automatic, for: original)
        try await runtime.openInBackground(#require(reopened.selection))
        #expect(runtime.gameBoyModel == .automatic)
        #expect(runtime.slots.map(\.id) == [1])
        #expect(try Data(contentsOf: legacySlot) == legacyState)
        try await runtime.loadSnapshot(1)
        try expectGameBoyCanvas(runtime, width: 160, height: 144)
    }

    @Test @MainActor
    func gameBoyModelsShareTheOriginalCartridgeSave() async throws {
        let folder = try gameBoyModelTestFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([gameBoyModelROM("conways-conquerors.gbc")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try library.setGameBoyModel(.gameBoy, for: game)
        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.gameBoyModel == .gameBoy)
        bootConwayMenu(runtime)
        let initial = try conwayLanguageLabel(runtime)
        try await runtime.closeInBackground()

        try library.setGameBoyModel(.gameBoyColor, for: game)
        try await runtime.openInBackground(#require(library.selection))
        #expect(runtime.gameBoyModel == .gameBoyColor)
        bootConwayMenu(runtime)
        pressGameBoyModel(.up, on: runtime)
        pressGameBoyModel(.a, on: runtime)
        let exported = folder.appending(path: "Changed language.sav")
        try await runtime.exportSave(to: exported)
        let changed = try Data(contentsOf: exported)
        #expect(changed.count == 8192)
        try await runtime.closeInBackground()
        let battery = paths.gameDirectory(game).appending(path: "Game.sav")
        #expect(try Data(contentsOf: battery) == changed)

        try library.setGameBoyModel(.gameBoy, for: game)
        let reopened = Library(paths: paths)
        try await runtime.openInBackground(#require(reopened.selection))
        #expect(runtime.gameBoyModel == .gameBoy)
        bootConwayMenu(runtime)
        #expect(try conwayLanguageLabel(runtime) != initial)
        try await runtime.exportSave(to: exported)
        #expect(try Data(contentsOf: exported) == changed)
    }
}

private func gameBoyModelTestFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "handheld-gb-model-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func gameBoyModelROM(_ name: String) -> URL {
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appending(path: ".build/fixtures/\(name)")
}

@MainActor
private func expectGameBoyCanvas(_ runtime: Runtime, width: Int, height: Int) throws {
    let image = try #require(runtime.video.frame?.full)
    #expect(image.width == width)
    #expect(image.height == height)
}

@MainActor
private func gameBoyPictureDigest(_ runtime: Runtime) throws -> SHA256.Digest {
    let image = try #require(runtime.video.frame?.full)
    return SHA256.hash(data: try #require(image.dataProvider?.data) as Data)
}

@MainActor
private func bootConwayMenu(_ runtime: Runtime) {
    runtime.togglePause()
    advanceGameBoyModel(runtime, frames: 179)
    pressGameBoyModel(.start, on: runtime)
}

@MainActor
private func conwayLanguageLabel(_ runtime: Runtime) throws -> Data {
    let image = try #require(runtime.video.frame?.full)
    let pixels = try #require(image.dataProvider?.data) as Data
    var label = Data()
    for y in 32..<42 {
        let start = y * image.bytesPerRow + 32 * 4
        label.append(pixels[start..<(start + 122 * 4)])
    }
    return label
}

@MainActor
private func advanceGameBoyModel(_ runtime: Runtime, frames: Int, input: InputReplay.Frame? = nil) {
    for _ in 0..<frames { runtime.advanceOneFrame(input: input) }
}

private enum ModelJoypad: UInt16 {
    case start = 3
    case up = 4
    case a = 8
}

@MainActor
private func pressGameBoyModel(_ button: ModelJoypad, on runtime: Runtime, wait: Int = 8) {
    let input = InputReplay.Frame(buttons: 1 << button.rawValue, touchX: 0, touchY: 0, touchDown: false)
    advanceGameBoyModel(runtime, frames: 2, input: input)
    advanceGameBoyModel(runtime, frames: wait)
}

import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test(arguments: ReplayFixture.allCases) @MainActor
    fileprivate func inputReplayRecreatesHomebrewAfterReopening(_ fixture: ReplayFixture) throws {
        try verifyInputReplay(fixture, resolution: .native)
    }

    @Test(.enabled(if: (try? StudioPaths().core(DSResolution.coreName)) != nil)) @MainActor
    fileprivate func inputReplayRecreatesHighResolutionDSAfterReopening() throws {
        try verifyInputReplay(.ds, resolution: .triple)
    }

    @Test @MainActor
    fileprivate func dsFirmwareLanguageReplaysAfterReopeningAndRejectsOtherLanguages() throws {
        try verifyInputReplay(.ds, resolution: .native, language: .japanese)
    }

    @Test @MainActor
    func closePreservesBatteryWhenInputReplayDestinationDisappears() throws {
        let fixture = ReplayFixture.gbc
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/\(fixture.rawValue)")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-replay-close-\(UUID())", directoryHint: .isDirectory)
        let files = FileManager.default
        let destination = folder.appending(path: "Replay", directoryHint: .isDirectory)
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true

        let replay = destination.appending(path: "Language.hhreplay")
        let moved = folder.appending(path: "Moved Replay", directoryHint: .isDirectory)
        defer {
            if files.fileExists(atPath: moved.path) { try? files.moveItem(at: moved, to: destination) }
            try? runtime.close()
        }

        try runtime.open(game)
        fixture.prepare(runtime)
        let before = folder.appending(path: "Before.sav")
        try runtime.exportSave(to: before)
        try runtime.startInputRecording(to: replay)
        fixture.interact(runtime)
        let current = folder.appending(path: "Current.sav")
        try runtime.exportSave(to: current)
        let expected = try Data(contentsOf: current)
        #expect(try Data(contentsOf: before) != expected)

        let battery = paths.classicBatteryURL(game)
        #expect(!files.fileExists(atPath: battery.path))
        try files.moveItem(at: destination, to: moved)
        #expect(throws: (any Error).self) { try runtime.close() }
        #expect(runtime.inputReplayMode == .recording)
        #expect((try? Data(contentsOf: battery)) == expected)

        try files.moveItem(at: moved, to: destination)
        try runtime.close()
        #expect(runtime.game == nil)
        #expect(try InputReplay.read(from: replay).frameCount == fixture.replayFrames)

        try runtime.open(game)
        try runtime.exportSave(to: current)
        #expect(try Data(contentsOf: current) == expected)
    }

    @MainActor
    private func verifyInputReplay(_ fixture: ReplayFixture, resolution: DSResolution,
                                   language: DSFirmwareLanguage = .firmware) throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures", directoryHint: .isDirectory)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-input-replay-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourcePaths = StudioPaths(data: folder.appending(path: "Recording"))
        let playerPaths = StudioPaths(data: folder.appending(path: "Playback"))
        let library = Library(paths: sourcePaths)
        let imported = try #require(try library.insert([fixtures.appending(path: fixture.rawValue)]))
        if resolution != .native { try library.setDSResolution(resolution, for: imported) }
        if language != .firmware { try library.setDSFirmwareLanguage(language, for: imported) }
        let reopened = Library(paths: sourcePaths)
        let game = try #require(reopened.games.first { $0.id == imported.id })
        #expect(game.dsFirmwareLanguage == language)
        let replay = folder.appending(path: "Game").appendingPathExtension(InputReplay.pathExtension)
        let recorder = Runtime(paths: sourcePaths)
        let player = Runtime(paths: playerPaths)
        recorder.muted = true
        player.muted = true
        defer {
            try? player.close()
            try? recorder.close()
        }

        if fixture == .ds {
            // Normal DS shutdown initializes the Wi-Fi settings and the virtual SD card image.
            // Give both profiles that initial boot before checking which files the replay changes.
            for runtime in [recorder, player] {
                try runtime.open(game)
                fixture.prepare(runtime)
                try runtime.close()
            }
        }

        try recorder.open(game)
        if fixture == .ds { #expect(recorder.dsResolution == resolution) }
        fixture.prepare(recorder)
        #expect(recorder.supportsInputReplay)
        try recorder.startInputRecording(to: replay)
        #expect(recorder.inputReplayMode == .recording)
        fixture.interact(recorder)
        try recorder.stopInputRecording()
        #expect(recorder.inputReplayMode == .idle)
        let expected = try ReplayPicture(recorder, inspectDSTiles: fixture == .ds)
        try recorder.close()

        try player.open(game)
        fixture.prepare(player)
        advance(player, frames: fixture.replayFrames)
        let checkpoint = try ReplayPicture(player, inspectDSTiles: fixture == .ds)
        #expect(expected.full != checkpoint.full)
        if fixture == .ds {
            #expect(expected.upperTile != checkpoint.upperTile)
            #expect(expected.lowerTile != checkpoint.lowerTile)
        }

        let playerSave = playerPaths.gameDirectory(game).appending(path: "Game.sav")
        let recordedSave = sourcePaths.gameDirectory(game).appending(path: "Game.sav")
        let originalSave: SHA256.Digest?
        if fixture == .gbc {
            let backup = folder.appending(path: "English.sav")
            try player.exportSave(to: backup)
            originalSave = SHA256.hash(data: try Data(contentsOf: backup))
            #expect(SHA256.hash(data: try Data(contentsOf: recordedSave)) != originalSave)
        } else {
            originalSave = nil
        }
        let dsFiles = fixture == .ds ? try DSReplayFiles(paths: playerPaths, game: game) : nil

        try player.playInputReplay(from: replay)
        #expect(player.paused)
        #expect(player.inputReplayMode == .playing)
        #expect(player.inputReplayFrameCount == fixture.replayFrames)
        let dsClone = try dsFiles?.modifyPlaybackCopy()
        try dsFiles?.expectLiveFilesUnchanged("After the isolated session opens")
        advance(player, frames: fixture.replayFrames, input: Joypad.b.input)
        #expect(player.inputReplayMode == .finished)
        #expect(player.inputReplayFrame == fixture.replayFrames)
        #expect(player.status?.contains("最后一帧一致") == true)
        let actual = try ReplayPicture(player, inspectDSTiles: fixture == .ds)
        #expect(actual == expected)
        try dsFiles?.expectLiveFilesUnchanged("After advancing the isolated session")
        try player.stopInputReplay()
        #expect(player.inputReplayMode == .idle)
        #expect(player.paused)
        #expect(try ReplayPicture(player, inspectDSTiles: fixture == .ds) == checkpoint)
        try dsFiles?.expectLiveFilesUnchanged("After reopening the live session", afterRemount: true)
        if let dsClone {
            #expect(!FileManager.default.fileExists(atPath: dsClone.path))
        }

        if language != .firmware {
            try reopened.setDSFirmwareLanguage(.english, for: game)
            let english = try #require(reopened.games.first { $0.id == game.id })
            try player.open(english)
            #expect(throws: (any Error).self) { try player.playInputReplay(from: replay) }
            #expect(player.inputReplayMode == .idle)
            #expect(try playerPaths.dsSystemProfile.workingDirectory(language: .japanese) !=
                    playerPaths.dsSystemProfile.workingDirectory(language: .english))
        }

        if let originalSave {
            let backup = folder.appending(path: "After replay.sav")
            try player.exportSave(to: backup)
            #expect(SHA256.hash(data: try Data(contentsOf: backup)) == originalSave)

            try player.playInputReplay(from: replay)
            advance(player, frames: fixture.replayFrames - 1)
            #expect(player.inputReplayMode == .playing)
            try player.close()
            #expect(SHA256.hash(data: try Data(contentsOf: playerSave)) == originalSave)
        }

        if fixture == .gb {
            let other = try #require(try library.insert([fixtures.appending(path: "dmg-acid2.gb")]))
            try player.open(other)
            player.togglePause()
            advance(player, frames: 70)
            let otherPicture = try ReplayPicture(player, inspectDSTiles: false)
            #expect(throws: (any Error).self) { try player.playInputReplay(from: replay) }
            #expect(player.inputReplayMode == .idle)
            #expect(try ReplayPicture(player, inspectDSTiles: false) == otherPicture)
        }
    }
}

private struct DSReplayFiles {
    private static let dldiImage = "melonDS DS/dldi_sd_card.bin"

    private let system: URL
    private let saves: URL
    private let marker = "replay-test-\(UUID()).txt"
    private let originalSystem: [String: SHA256.Digest]
    private let originalSaves: [String: SHA256.Digest]
    private let originalSavesAfterRemount: [String: SHA256.Digest]
    private let priorTemporaryItems: Set<String>

    init(paths: StudioPaths, game: Game) throws {
        system = try paths.dsSystemProfile.workingDirectory(language: game.dsFirmwareLanguage)
        saves = paths.gameDirectory(game)
        try Data("Live DS system profile".utf8).write(to: system.appending(path: marker))
        try Data("Live DS game save".utf8).write(to: saves.appending(path: marker))
        originalSystem = try Self.digests(under: system)
        originalSaves = try Self.digests(under: saves)
        originalSavesAfterRemount = try Self.digests(under: saves, normalizingRemount: true)
        let files = FileManager.default
        priorTemporaryItems = Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path))
    }

    func modifyPlaybackCopy() throws -> URL {
        let files = FileManager.default
        let additions = Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path))
            .subtracting(priorTemporaryItems)
        // The unique marker distinguishes this replay's clone from unrelated temporary directories.
        let clone = try #require(additions.map { files.temporaryDirectory.appending(path: $0) }.first {
            files.fileExists(atPath: $0.appending(path: "System").appending(path: marker).path)
        })
        let copiedSystem = clone.appending(path: "System").appending(path: marker)
        let disposableSave = clone.appending(path: "Saves").appending(path: marker)
        #expect(try Data(contentsOf: copiedSystem) == Data(contentsOf: system.appending(path: marker)))
        #expect(!files.fileExists(atPath: disposableSave.path))
        try Data("Replay DS system changes".utf8).write(to: copiedSystem)
        try Data("Replay DS save changes".utf8).write(to: disposableSave)
        return clone
    }

    func expectLiveFilesUnchanged(_ phase: Comment, afterRemount: Bool = false) throws {
        let liveSystem = try Self.digests(under: system)
        let liveSaves = try Self.digests(under: saves, normalizingRemount: afterRemount)
        #expect(liveSystem == originalSystem, phase)
        #expect(liveSaves == (afterRemount ? originalSavesAfterRemount : originalSaves), phase)
    }

    private static func digests(under folder: URL, normalizingRemount: Bool = false) throws -> [String: SHA256.Digest] {
        var result: [String: SHA256.Digest] = [:]
        for relativePath in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appending(path: relativePath)
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
                result[relativePath] = normalizingRemount && relativePath == dldiImage
                    ? digestAfterDLDIRemount(bytes)
                    : SHA256.hash(data: bytes)
            }
        }
        return result
    }

    private static func digestAfterDLDIRemount(_ image: Data) -> SHA256.Digest {
        // melonDS reinjects the ROM into the virtual card on ordinary boot. Ignore only
        // creation and modification timestamps on the known Quina entry at the FAT32 root.
        guard let entry = quinaFATRootEntry(in: image) else { return SHA256.hash(data: image) }
        var hash = SHA256()
        hash.update(data: image[..<(entry + 14)])
        hash.update(data: image[(entry + 18)..<(entry + 22)])
        hash.update(data: image[(entry + 26)...])
        return hash.finalize()
    }

    private static func quinaFATRootEntry(in image: Data) -> Int? {
        guard image.count >= 512 else { return nil }
        func littleEndian32(at offset: Int) -> Int {
            image.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) }
        }
        let partition = littleEndian32(at: 454) * 512
        guard partition + 90 <= image.count,
              image[(partition + 82)..<(partition + 90)].elementsEqual("FAT32   ".utf8) else { return nil }
        let bytesPerSector = Int(image[partition + 11]) | Int(image[partition + 12]) << 8
        let reservedSectors = Int(image[partition + 14]) | Int(image[partition + 15]) << 8
        let totalFATSectors = Int(image[partition + 16]) * littleEndian32(at: partition + 36)
        let rootCluster = littleEndian32(at: partition + 44)
        guard rootCluster >= 2 else { return nil }
        let rootOffset = partition + (reservedSectors + totalFATSectors
                                      + (rootCluster - 2) * Int(image[partition + 13])) * bytesPerSector
        guard rootOffset + 32 <= image.count,
              image[rootOffset..<(rootOffset + 11)].elementsEqual("QUINA   NDS".utf8) else { return nil }
        return rootOffset
    }
}

private enum ReplayFixture: String, CaseIterable {
    case gb = "libbet.gb"
    case gbc = "conways-conquerors.gbc"
    case gba = "varooom-3d.gba"
    case ds = "quina.nds"

    var replayFrames: Int {
        switch self {
        case .gb: 47
        case .gbc: 20
        case .gba: 217
        case .ds: 27
        }
    }

    @MainActor
    func prepare(_ runtime: Runtime) {
        runtime.togglePause()
        advance(runtime, frames: 179)
        switch self {
        case .gb:
            press(.start, thenWait: 45, on: runtime)
        case .gba:
            break
        case .gbc:
            press(.start, thenWait: 8, on: runtime)
        case .ds:
            press(.start, thenWait: 53, on: runtime)
            touch(CGPoint(x: 110, y: 50), thenWait: 68, on: runtime)
        }
    }

    @MainActor
    func interact(_ runtime: Runtime) {
        switch self {
        case .gb:
            press(.a, thenWait: 45, on: runtime)
        case .gbc:
            press(.up, thenWait: 8, on: runtime)
            press(.a, thenWait: 8, on: runtime)
        case .gba:
            press(.a, thenWait: 90, on: runtime)
            press(.a, thenWait: 90, on: runtime)
            advance(runtime, frames: 25, input: Joypad.right.input)
            advance(runtime, frames: 8)
        case .ds:
            touch(CGPoint(x: 18, y: 99), thenWait: 23, on: runtime)
        }
    }

    @MainActor
    private func press(_ button: Joypad, thenWait wait: Int, on runtime: Runtime) {
        advance(runtime, frames: 2, input: button.input)
        advance(runtime, frames: wait)
    }

    @MainActor
    private func touch(_ position: CGPoint, thenWait wait: Int, on runtime: Runtime) {
        let size = CGSize(width: 256, height: 192)
        runtime.setTouch(position, size: size)
        advance(runtime, frames: 4)
        runtime.setTouch(nil, size: size)
        advance(runtime, frames: wait)
    }
}

private struct ReplayPicture: Equatable {
    let full: SHA256.Digest
    let upperTile: SHA256.Digest?
    let lowerTile: SHA256.Digest?

    @MainActor
    init(_ runtime: Runtime, inspectDSTiles: Bool) throws {
        let image = try #require(runtime.video.frame?.full)
        let provider = try #require(image.dataProvider?.data)
        let pixels = provider as Data
        full = SHA256.hash(data: pixels)
        if inspectDSTiles {
            let scale = runtime.dsResolution.rawValue
            try #require(image.width == 256 * scale && image.height == 384 * scale)
            upperTile = Self.digestDSTile(in: pixels, stride: image.bytesPerRow, y: 6, scale: scale)
            lowerTile = Self.digestDSTile(in: pixels, stride: image.bytesPerRow, y: 219, scale: scale)
        } else {
            upperTile = nil
            lowerTile = nil
        }
    }

    private static func digestDSTile(in pixels: Data, stride: Int, y: Int, scale: Int) -> SHA256.Digest {
        var hash = SHA256()
        for row in y * scale..<(y + 22) * scale {
            let start = row * stride + 54 * 4 * scale
            hash.update(data: pixels[start..<(start + 23 * 4 * scale)])
        }
        return hash.finalize()
    }
}

@MainActor
private func advance(_ runtime: Runtime, frames: Int, input: InputReplay.Frame? = nil) {
    for _ in 0..<frames {
        runtime.advanceOneFrame(input: input)
    }
}

private enum Joypad: UInt16 {
    case b = 0
    case start = 3
    case up = 4
    case right = 7
    case a = 8

    var input: InputReplay.Frame {
        InputReplay.Frame(buttons: 1 << rawValue, touchX: 0, touchY: 0, touchDown: false)
    }
}

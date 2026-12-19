import Foundation
import Testing
@testable import ROMCatalog
@testable import HandheldStudio

private let compressedSwitchFixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/switch-nsz-qa", directoryHint: .isDirectory)

@Test(.enabled(if: FileManager.default.fileExists(
    atPath: compressedSwitchFixtures.appending(path: "nsp-block/compressed/Studio Public.nsz").path)))
@MainActor
func importsCompressedSwitchBackupsAndDeduplicatesTheRestoredROM() async throws {
    let fixture = try ZIPImportFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: fixture.root) }
    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let solid = compressedSwitchFixtures.appending(path: "nsp-solid/compressed/Studio Public.nsz")
    let block = compressedSwitchFixtures.appending(path: "nsp-block/compressed/Studio Public.nsz")
    let solidSource = try Data(contentsOf: solid)
    let blockSource = try Data(contentsOf: block)
    async let first = library.importFiles([solid])
    async let second = library.importFiles([block])
    let (firstGames, secondGames) = try await (first, second)
    let game = try #require(firstGames.first)
    #expect(firstGames.map(\.id) == secondGames.map(\.id))
    #expect(game.platform == .switchConsole)
    #expect(game.url.pathExtension == "nsp")
    #expect(try Data(contentsOf: solid) == solidSource)
    #expect(try Data(contentsOf: block) == blockSource)

    let oracle = compressedSwitchFixtures.appending(path: "original/Studio Public.nsp")
    try expectSameSwitchContents(original: oracle, restored: game.url)

    let zipped = try fixture.storedZIP("Compressed Switch.zip", entries: [
        .init(name: "Switch/Alias.NSZ", payload: blockSource)
    ])
    #expect(try await library.importFiles([zipped]).map(\.id) == [game.id])
    let broken = fixture.root.appending(path: "Broken.nsz")
    let shortened = Data(blockSource.dropLast(32))
    try shortened.write(to: broken)
    let root = library.paths.importedGamesDirectory
    let before = Set(try files.contentsOfDirectory(atPath: root.path))
    await #expect(throws: (any Error).self) { try await library.importFiles([broken]) }
    #expect(try Data(contentsOf: broken) == shortened)
    #expect(Set(try files.contentsOfDirectory(atPath: root.path)) == before)
    #expect(library.games.map(\.id) == [game.id])
}

@Test(.enabled(if: FileManager.default.fileExists(
    atPath: compressedSwitchFixtures.appending(path: "xci-block/compressed/Studio Public.xcz").path)))
@MainActor
func importsCompressedSwitchCartridgePreservingContentAndPartitions() async throws {
    let fixture = try ZIPImportFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: fixture.root) }
    let source = compressedSwitchFixtures.appending(path: "xci-block/compressed/Studio Public.xcz")
    let originalBytes = try Data(contentsOf: source)
    let tooSmall = fixture.root.appending(path: "Limited.xci")
    #expect(throws: SwitchCompressedArchive.Issue.exceedsLimit) {
        try SwitchCompressedArchive.expand(source, to: tooSmall, maximumOutputSize: 128)
    }
    #expect(!files.fileExists(atPath: tooSmall.path))

    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let games = try await library.importFiles([source])
    let game = try #require(games.first)
    #expect(game.url.pathExtension == "xci")
    let inspection = try #require(SwitchContainerInspection.inspect(game.url))
    #expect(inspection.issue == nil)
    #expect(inspection.hasNormalPartition == true)
    #expect(try Data(contentsOf: source) == originalBytes)
    let zipped = try fixture.storedZIP("Compressed Cartridge.zip", entries: [
        .init(name: "Cartridge/Alias.XCZ", payload: originalBytes)
    ])
    #expect(try await library.importFiles([zipped]).map(\.id) == [game.id])
    try expectSameSwitchContents(original: compressedSwitchFixtures.appending(path: "original/Studio Public.xci"),
                                 restored: game.url)
}

private func expectSameSwitchContents(original: URL, restored: URL) throws {
    let expected = try FileHandle(forReadingFrom: original)
    let normalized = try FileHandle(forReadingFrom: restored)
    defer {
        try? expected.close()
        try? normalized.close()
    }
    let originalMembers = try SwitchContainerInspection.contentArchives(in: expected, for: original)
    let restoredMembers = try SwitchContainerInspection.contentArchives(in: normalized, for: restored)
    try #require(!originalMembers.isEmpty)
    try #require(Set(originalMembers.keys) == Set(restoredMembers.keys))
    for (name, range) in originalMembers {
        let restoredRange = try #require(restoredMembers[name])
        try expected.seek(toOffset: range.lowerBound)
        try normalized.seek(toOffset: restoredRange.lowerBound)
        #expect(try expected.read(upToCount: range.count) == normalized.read(upToCount: restoredRange.count))
    }
}

@Test @MainActor
func zipImportKeepsGameIdentityAndSaveWhenReimportingRenamedContents() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let originalData = Data(repeating: 0x39, count: 32 * 1024)
    let original = try fixture.deflatedZIP("Original.zip", path: "Nested/测试卡带.gbc", bytes: originalData)
    let rawZIP = try Data(contentsOf: original)
    #expect(rawZIP[8] == 8)

    let paths = StudioPaths(data: fixture.libraryDirectory)
    let library = Library(paths: paths)
    let initial = try await library.importFiles([original])
    let game = try #require(initial.first)
    #expect(initial.count == 1)
    #expect(game.platform == .gbc)
    #expect(game.url.lastPathComponent == "测试卡带.gbc")
    #expect(try Data(contentsOf: game.url) == originalData)

    let save = paths.gameDirectory(game).appending(path: "Game.sav")
    try FileManager.default.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
    let progress = Data(repeating: 0x71, count: 32 * 1024)
    try progress.write(to: save)
    try FileManager.default.removeItem(at: original)

    let renamed = try fixture.storedZIP("Relocated.zip", entries: [
        .init(name: "Different Folder/Renamed game.GBC", payload: originalData)
    ])
    let reopened = Library(paths: paths)
    #expect(reopened.games.map(\.id) == [game.id])
    #expect(try Data(contentsOf: game.url) == originalData)
    let repeated = try await reopened.importFiles([renamed])
    #expect(repeated.map(\.id) == [game.id])
    #expect(repeated.map(\.url) == [game.url])
    #expect(reopened.games.count == 1)
    #expect(try Data(contentsOf: save) == progress)
}

@Test @MainActor
func zipImportUsesTheGBColorFlagForLooseAndArchivedBackups() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let loose = fixture.root.appending(path: "Loose.GB")
    var payload = Data(repeating: 0, count: 0x150)
    payload[0x143] = 0x80
    try payload.write(to: loose)
    payload[0x143] = 0xc0
    let archive = try fixture.storedZIP("Color backups.zip", entries: [.init(name: "Shelf/Archived.gb", payload: payload)])

    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let games = try await library.importFiles([loose, archive])
    #expect(Set(games.map(\.url.lastPathComponent)) == ["Loose.GB", "Archived.gb"])
    #expect(games.map(\.platform) == [.gbc, .gbc])
    #expect(games.allSatisfy { ROMInspection.inspect($0.url)?.header == .invalid })
}

@Test @MainActor
func zipImportHandlesStoredROMsFromAllSixPlatformsWithLooseFiles() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let samples: [(String, Platform)] = [
        ("dmg-acid2.gb", .gb), ("conways-conquerors.gbc", .gbc), ("varooom-3d.gba", .gba),
        ("quina.nds", .ds), ("2048-3ds.3dsx", .threeDS), ("2048-switch.nro", .switchConsole)
    ]
    let entries = try samples.map { name, platform in
        ZIPFixtureEntry(name: "Collection/\(platform.shortName)/\(name)",
                        payload: try Data(contentsOf: publicROMFixture(name)))
    }
    let source = try fixture.storedZIP("Multi-platform.ZIP", entries: entries + [
        .init(name: "Collection/Readme.txt", payload: Data("Extra file".utf8)),
        .init(name: "Collection/Installable.cia", payload: Data([0])),
        .init(name: "__MACOSX/Collection/._dmg-acid2.gb", payload: Data([0]))
    ])
    let loose = fixture.root.appending(path: "Loose.gb")
    try FileManager.default.copyItem(at: publicROMFixture("rtc3test.gb"), to: loose)

    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let imported = try await library.importFiles([source, loose])
    #expect(imported.count == 7)
    #expect(library.games.count == 7)
    #expect(imported.contains { $0.url.resolvingSymlinksInPath() == loose.resolvingSymlinksInPath() })
    for (name, platform) in samples {
        let game = try #require(imported.first { $0.url.lastPathComponent == name })
        #expect(game.platform == platform)
        #expect(try Data(contentsOf: game.url) == Data(contentsOf: publicROMFixture(name)))
    }
}

@Test @MainActor
func zipImportsThreeDSApplicationsAndDemosWithoutAddingPatches() async throws {
    let fixture = try ZIPImportFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: fixture.root) }
    let application = CIAUpdateFixture(category: 0x00040000)
    let demo = CIAUpdateFixture(category: 0x00040002)
    let archive = try fixture.storedZIP("3DS Collection.zip", entries: [
        .init(name: "Games/Full.CIA", payload: application.bytes),
        .init(name: "Demos/Trial.cia", payload: demo.bytes),
        .init(name: "Updates/Patch.cia", payload: CIAUpdateFixture().bytes),
        .init(name: "DLC/Extra.cia", payload: CIAUpdateFixture(category: 0x0004008C).bytes),
        .init(name: "Extras/Invalid.cia", payload: Data([1, 2]))
    ])
    let paths = StudioPaths(data: fixture.libraryDirectory)
    let library = Library(paths: paths)
    let imported = try await library.importFiles([archive])
    #expect(imported.map(\.platform) == [.threeDS, .threeDS])
    #expect(imported.map { $0.url.lastPathComponent } == ["Full.cia", "Trial.cia"])
    #expect(try imported.map { try Data(contentsOf: $0.url) } == [application.bytes, demo.bytes])

    let renamed = try fixture.storedZIP("Another archive.zip", entries: [
        .init(name: "Renamed application.cia", payload: application.bytes)
    ])
    #expect(try await library.importFiles([renamed]).map(\.id) == imported.prefix(1).map(\.id))
    try files.removeItem(at: archive)
    try files.removeItem(at: renamed)
    let reopened = Library(paths: paths)
    for (game, titleID) in zip(imported, [UInt64(0x000400000F57A400), 0x000400020F57A400]) {
        let entry = try #require(reopened.games.first { $0.id == game.id })
        let installed = try await reopened.prepareThreeDSApplication(entry)
        #expect(installed.threeDSInstalledApplication?.titleID == titleID)
    }
}

@Test @MainActor
func concurrentZIPImportsOfRenamedROMsShareOneLibraryEntry() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let payload = Data(repeating: 0x4A, count: 32 * 1024)
    let firstZIP = try fixture.storedZIP("First.zip", entries: [
        .init(name: "First folder/First copy.gbc", payload: payload)
    ])
    let secondZIP = try fixture.storedZIP("Second.zip", entries: [
        .init(name: "Second folder/Second copy.GBC", payload: payload)
    ])
    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    async let first = library.importFiles([firstZIP])
    async let second = library.importFiles([secondZIP])
    let (firstGames, secondGames) = try await (first, second)
    #expect(firstGames.count == 1)
    #expect(firstGames.map(\.url) == secondGames.map(\.url))
    #expect(firstGames.map(\.id) == secondGames.map(\.id))
    #expect(library.games.map(\.id) == firstGames.map(\.id))
}

@Test @MainActor
func zipImportPreservesUnmarkedUTF8AndLegacyCP437InOneArchive() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let chinese = Data([1, 2, 3])
    let french = Data([4, 5, 6])
    let cp437Name = Array("Old/Caf".utf8) + [0x82] + Array(".gba".utf8)
    let source = try fixture.storedZIP("Mixed filename encodings.zip", entries: [
        .init(name: "New/中文游戏.gba", payload: chinese, usesUTF8: false),
        .init(name: cp437Name, payload: french, usesUTF8: false)
    ])
    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let imported = try await library.importFiles([source])
    #expect(imported.map { $0.url.lastPathComponent } == ["中文游戏.gba", "Café.gba"])
    #expect(try imported.map { try Data(contentsOf: $0.url) } == [chinese, french])
}

@Test @MainActor
func zipImportReadsZIP64CentralDirectory() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let payload = Data([1, 2, 3, 4])
    let source = try fixture.storedZIP("ZIP64.zip", entries: [
        .init(name: "Pack/ZIP64 Sample.gba", payload: payload)
    ], zip64: true)
    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let imported = try await library.importFiles([source])
    #expect(imported.count == 1)
    let game = try #require(imported.first)
    #expect(game.url.lastPathComponent == "ZIP64 Sample.gba")
    #expect(try Data(contentsOf: game.url) == payload)
}

@Test @MainActor
func zipImportSkipsUnsafeNamesLinksAndUnrelatedMembers() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let outside = fixture.root.appending(path: "Outside.gba")
    let payload = Data([1, 2, 3, 4])
    let source = try fixture.storedZIP("Unsafe paths.zip", entries: [
        .init(name: "../Escape.gba", payload: payload),
        .init(name: outside.path, payload: payload),
        .init(name: "C:/drive-escape.nds", payload: payload),
        .init(name: "Pack/Alias.gb", payload: Data(outside.path.utf8), mode: 0o120777),
        .init(name: "Pack/Readme.txt", payload: payload),
        .init(name: "Pack/有效游戏.gba", payload: payload)
    ])
    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let imported = try await library.importFiles([source])
    #expect(imported.map { $0.url.lastPathComponent } == ["有效游戏.gba"])
    let game = try #require(imported.first)
    #expect(try Data(contentsOf: game.url) == payload)
    #expect(!FileManager.default.fileExists(atPath: outside.path))
    #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Escape.gba").path))
}

@Test @MainActor
func archiveImportPreservesTypedContainerFailuresForLooseAndZippedBackups() async throws {
    let fixture = try ZIPImportFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: fixture.root) }
    let badHeader = Data(repeating: 0, count: 16)
    let loose = fixture.root.appending(path: "测试 100%.nsz")
    try badHeader.write(to: loose)
    let zipped = try fixture.storedZIP("测试包 100%.zip", entries: [
        .init(name: "Game/Bad.nsz", payload: badHeader)
    ])
    let paths = StudioPaths(data: fixture.libraryDirectory)
    let library = Library(paths: paths)
    let scenarios = [(loose, "Switch 压缩备份"), (zipped, "ZIP 压缩包")]
    for (source, label) in scenarios {
        do {
            _ = try await library.importFiles([source])
            Issue.record("The invalid container was accepted")
        } catch let issue as ROMArchiveImport.Issue {
            guard case .archive(_, let filename, let underlying) = issue else {
                Issue.record("The archive context was lost")
                continue
            }
            #expect(filename == source.lastPathComponent)
            #expect((underlying as? SwitchContainerInspection.Issue) == .invalidHeader)
            #expect(RuntimeAlerts.message(for: issue) ==
                "无法导入\(label)「\(filename)」。Switch 游戏包或卡带备份的文件头无效。")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
    #expect(library.games.isEmpty)
    #expect(!files.fileExists(atPath: paths.library.path))
    #expect(try files.contentsOfDirectory(atPath: paths.importedGamesDirectory.path).isEmpty)
}

@Test @MainActor
func zipImportRejectsBadChecksumsMalformedArchivesAndEmptySelections() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let paths = StudioPaths(data: fixture.libraryDirectory)
    let library = Library(paths: paths)
    let checksum = try fixture.storedZIP("Wrong checksum.zip", entries: [
        .init(name: "Valid.gba", payload: Data([1, 2])),
        .init(name: "Corrupted.gb", payload: Data([3, 4]), corruptChecksum: true)
    ])
    let encrypted = try fixture.storedZIP("Encrypted.zip", entries: [
        .init(name: "Protected.nds", payload: Data([5, 6]), encrypted: true)
    ])
    let unrelated = try fixture.storedZIP("No games.zip", entries: [
        .init(name: "Readme.md", payload: Data([7, 8])),
        .init(name: "Only installable.cia", payload: Data([9]))
    ])
    let malformed = fixture.root.appending(path: "Truncated.zip")
    try Data([0x50, 0x4B, 0x03, 0x04, 0x14]).write(to: malformed)

    for source in [checksum, encrypted, unrelated, malformed] {
        await #expect(throws: (any Error).self) { try await library.importFiles([source]) }
        #expect(library.games.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.library.path))
    }
    let savedFiles = FileManager.default.enumerator(at: fixture.libraryDirectory, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL } ?? []
    #expect(savedFiles.allSatisfy { Platform.detect($0) == nil })
}

@Test @MainActor
func cancelledZIPImportDoesNotAddGames() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let source = try fixture.storedZIP("Cancelled.zip", entries: [
        .init(name: "Game.gba", payload: Data([1, 2, 3]))
    ])
    let library = Library(paths: StudioPaths(data: fixture.libraryDirectory))
    let task = Task { @MainActor in try await library.importFiles([source]) }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(library.games.isEmpty)
}

@Test @MainActor
func splitSwitchImportKeepsIdentityAfterReopeningAndChangingLayout() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let payload = switchPackage()
    let original = fixture.root.appending(path: "Cartridge.nsp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
    let parts = try writeSwitchParts(payload, in: original, names: ["00", "01", "02"])
    let paths = StudioPaths(data: fixture.libraryDirectory)
    let library = Library(paths: paths)
    let imported = try await library.importFiles([parts[1], original, parts[2]])
    let game = try #require(imported.first)
    #expect(imported.count == 1)
    #expect(game.platform == .switchConsole)
    #expect(game.url.lastPathComponent == "Cartridge.nsp")
    #expect(try Data(contentsOf: game.url) == payload)
    #expect(try parts.reduce(into: Data()) { $0.append(try Data(contentsOf: $1)) } == payload)
    try library.setSwitchEngine(.ryubing, for: game)

    try FileManager.default.removeItem(at: original)
    let renamed = try writeSwitchParts(payload, in: fixture.root,
                                       names: ["Renamed.nsp.00", "Renamed.nsp.01", "Renamed.nsp.02"])
    let reopened = Library(paths: paths)
    async let first = reopened.importFiles([renamed[2]])
    async let second = reopened.importFiles([renamed[0]])
    let (firstGames, secondGames) = try await (first, second)
    #expect(firstGames.map(\.url) == [game.url])
    #expect(secondGames.map(\.id) == [game.id])
    #expect(reopened.games.map(\.id) == [game.id])
    #expect(reopened.games.first?.switchEngine == .ryubing)
}

@Test @MainActor
func splitSwitchImportRejectsAContainerMissingItsFinalRange() async throws {
    let fixture = try ZIPImportFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let paths = StudioPaths(data: fixture.libraryDirectory)
    let library = Library(paths: paths)
    let parts = try writeSwitchParts(switchPackage(), in: fixture.root,
                                      names: ["Truncated.nsp.00", "Truncated.nsp.01", "Truncated.nsp.02"])
    try FileManager.default.removeItem(at: parts[2])
    await #expect(throws: (any Error).self) { try await library.importFiles([parts[0]]) }
    #expect(library.games.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: paths.library.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.importedGamesDirectory.path).isEmpty)
}

private func switchPackage() -> Data {
    let header = Data("PFS0".utf8) + Data([1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0])
    let entry = Data(repeating: 0, count: 8) + Data([97]) + Data(repeating: 0, count: 15)
    return header + entry + Data("Test.nca\0".utf8) + Data(0..<97)
}

private func writeSwitchParts(_ payload: Data, in directory: URL, names: [String]) throws -> [URL] {
    try names.enumerated().map { index, name in
        let start = index * 55
        let file = directory.appending(path: name)
        try payload[start..<min(start + 55, payload.count)].write(to: file)
        return file
    }
}

private func publicROMFixture(_ name: String) -> URL {
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/\(name)")
}

struct ZIPImportFixture {
    let root: URL

    var libraryDirectory: URL {
        root.appending(path: "Library", directoryHint: .isDirectory)
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ZIPImport-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func deflatedZIP(_ name: String, path: String, bytes: Data) throws -> URL {
        let input = root.appending(path: path)
        let archive = root.appending(path: name)
        try FileManager.default.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: input)
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        command.arguments = ["-q", "-9", archive.path, path]
        command.currentDirectoryURL = root
        try command.run()
        command.waitUntilExit()
        try #require(command.terminationStatus == 0)
        return archive
    }

    func storedZIP(_ name: String, entries: [ZIPFixtureEntry], zip64: Bool = false) throws -> URL {
        let archive = root.appending(path: name)
        var body = Data()
        var directory = Data()
        for entry in entries {
            let filename = entry.name
            let flags: UInt16 = (entry.usesUTF8 ? 0x0800 : 0) | (entry.encrypted ? 1 : 0)
            let byteCount = UInt32(entry.payload.count)
            let crc = crc32(entry.payload) ^ (entry.corruptChecksum ? 1 : 0)
            let offset = UInt32(body.count)
            body.zipWord(UInt32(0x04034b50))
            body.zipWord(UInt16(20))
            body.zipWord(flags)
            body.zipWord(UInt16(0))
            body.zipWord(UInt32(0))
            body.zipWord(crc)
            body.zipWord(byteCount)
            body.zipWord(byteCount)
            body.zipWord(UInt16(filename.count))
            body.zipWord(UInt16(0))
            body.append(contentsOf: filename)
            body.append(entry.payload)

            directory.zipWord(UInt32(0x02014b50))
            directory.zipWord(UInt16(0x0314))
            directory.zipWord(UInt16(20))
            directory.zipWord(flags)
            directory.zipWord(UInt16(0))
            directory.zipWord(UInt32(0))
            directory.zipWord(crc)
            directory.zipWord(byteCount)
            directory.zipWord(byteCount)
            directory.zipWord(UInt16(filename.count))
            directory.zipWord(UInt64(0))
            directory.zipWord(UInt32(entry.mode) << 16)
            directory.zipWord(offset)
            directory.append(contentsOf: filename)
        }

        let directoryOffset = UInt32(body.count)
        body.append(directory)
        if zip64 {
            let recordOffset = UInt64(body.count)
            body.zipWord(UInt32(0x06064b50))
            body.zipWord(UInt64(44))
            body.zipWord(UInt16(45))
            body.zipWord(UInt16(45))
            body.zipWord(UInt64(0))
            body.zipWord(UInt64(entries.count))
            body.zipWord(UInt64(entries.count))
            body.zipWord(UInt64(directory.count))
            body.zipWord(UInt64(directoryOffset))

            body.zipWord(UInt32(0x07064b50))
            body.zipWord(UInt32(0))
            body.zipWord(recordOffset)
            body.zipWord(UInt32(1))
        }
        body.zipWord(UInt32(0x06054b50))
        body.zipWord(UInt32(0))
        body.zipWord(zip64 ? UInt16.max : UInt16(entries.count))
        body.zipWord(zip64 ? UInt16.max : UInt16(entries.count))
        body.zipWord(zip64 ? UInt32.max : UInt32(directory.count))
        body.zipWord(zip64 ? UInt32.max : directoryOffset)
        body.zipWord(UInt16(0))
        try body.write(to: archive)
        return archive
    }
}

struct ZIPFixtureEntry {
    let name: [UInt8]
    let payload: Data
    var mode: UInt16 = 0o100644
    var corruptChecksum = false
    var encrypted = false
    var usesUTF8 = true
}

extension ZIPFixtureEntry {
    init(name: String, payload: Data, mode: UInt16 = 0o100644,
         corruptChecksum: Bool = false, encrypted: Bool = false, usesUTF8: Bool = true) {
        self.init(name: Array(name.utf8), payload: payload, mode: mode,
                  corruptChecksum: corruptChecksum, encrypted: encrypted, usesUTF8: usesUTF8)
    }
}

private extension Data {
    mutating func zipWord<T: FixedWidthInteger>(_ value: T) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}

private let zipChecksumTable: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)
    for _ in 0..<8 {
        value = (value >> 1) ^ (value & 1 == 1 ? 0xEDB88320 : 0)
    }
    return value
}

private func crc32(_ bytes: Data) -> UInt32 {
    var result = UInt32.max
    for byte in bytes {
        let index = Int((result ^ UInt32(byte)) & 0xff)
        result = (result >> 8) ^ zipChecksumTable[index]
    }
    return ~result
}

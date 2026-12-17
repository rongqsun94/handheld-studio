import CryptoKit
import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio
@testable import ROMCatalog

@Test
func switchCompressedArchiveRestoresPackageMembersAndCleansFailedOutputs() throws {
    try withSwitchBackupFolder { folder in
        let source = folder.appending(path: "game.nsz")
        let output = folder.appending(path: "game.nsp")
        let ticket = Data([7, 1, 8, 2])
        let (compressed, original) = testCompressedContent()
        try switchRepackTable([("program.ncz", compressed, nil), ("program.tik", ticket, nil)], hashed: false)
            .write(to: source)

        #expect(throws: SwitchCompressedArchive.Issue.exceedsLimit) {
            try SwitchCompressedArchive.expand(source, to: output, maximumOutputSize: 1024)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        let written = try SwitchCompressedArchive.expand(source, to: output)
        #expect(written == UInt64(try Data(contentsOf: output).count))
        #expect(try switchRepackMembers(output, hashed: false) == ["program.nca": original, "program.tik": ticket])
        #expect(throws: SwitchCompressedArchive.Issue.destinationExists) {
            try SwitchCompressedArchive.expand(source, to: output)
        }
        #expect(try switchRepackMembers(output, hashed: false)["program.nca"] == original)

        let bad = folder.appending(path: "bad.nsz")
        let partial = folder.appending(path: "bad.nsp")
        try switchRepackTable([("program.ncz", compressed + [0], nil)], hashed: false).write(to: bad)
        #expect(throws: SwitchNCZ.Issue.invalidStream) { try SwitchCompressedArchive.expand(bad, to: partial) }
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }
}

@Test
func switchCompressedArchiveRebuildsCardOffsetsFromStaleHeaderAndTrimmedPartition() throws {
    try withSwitchBackupFolder { folder in
        let source = folder.appending(path: "card.xcz")
        let output = folder.appending(path: "card.xci")
        let (compressed, original) = testCompressedContent()
        let normalBytes = Data([19, 23, 29, 31])
        let normal = switchRepackTable([("control.nca", normalBytes, nil)], hashed: true)
        let secure = switchRepackTable([("program.ncz", compressed, nil)], hashed: true)
        // This matches the upstream packer's stale HEAD and rounded final partition convention.
        let actualRootOffset = 0x10000
        let rootHeaderSize = 16 + 2 * 64 + "normal".utf8.count + "secure".utf8.count + 2
        let actualEnd = actualRootOffset + rootHeaderSize + normal.count + secure.count
        let omitted = (0x200 - actualEnd % 0x200) % 0x200
        try #require(omitted > 0)
        let root = switchRepackTable(
            [("normal", normal, nil), ("secure", secure, UInt64(secure.count + omitted))], hashed: true)
        var prefix = Data(repeating: 0, count: actualRootOffset)
        prefix.replaceSubrange(0x1100..<0x1104, with: "HEAD".utf8)
        prefix.replaceSubrange(0x1130..<0x1138, with: switchRepackLE(0x12000, 8))
        prefix.replaceSubrange(0x1138..<0x1140, with: switchRepackLE(0x200, 8))
        prefix[0x10] = 0x78
        prefix[0x1000] = 0x6b
        prefix[0x8100] = 0x13
        try (prefix + root).write(to: source)

        let count = try SwitchCompressedArchive.expand(source, to: output)
        let result = try Data(contentsOf: output)
        #expect(count == UInt64(result.count))
        #expect(result[0x10] == 0x78 && result[0x1000] == 0x6b && result[0x8100] == 0x13)
        let check = try #require(SwitchContainerInspection.inspect(output))
        #expect(check.issue == nil && check.hasCardInitialData == true && check.hasNormalPartition == true)

        let file = try FileHandle(forReadingFrom: output)
        defer { try? file.close() }
        let card = try SwitchContainerInspection.cardLayout(in: file, end: count)
        #expect(card.partitionOffset == actualRootOffset)
        #expect(SHA256.hash(data: card.partitions.header).elementsEqual(result[0x1140..<0x1160]))
        let ranges = card.partitions.ranges
        let normalRange = try #require(ranges["normal"])
        let secureRange = try #require(ranges["secure"])
        #expect(try switchRepackMembers(output, hashed: true, range: normalRange) == ["control.nca": normalBytes])
        #expect(try switchRepackMembers(output, hashed: true, range: secureRange) == ["program.nca": original])
        let page = SwitchContainerInspection.littleEndian(card.header[0x104..<0x108])
        #expect(card.headerOffset + page * 0x200 == secureRange.lowerBound)
    }
}

@Test
func switchAddOnImportPublishesMatchingCompressedUpdatesAndPreservesOrdinaryReferences() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let paths = StudioPaths(data: fixture.folder.appending(path: "Studio"))
    let base = try fixture.package([.baseProgram, .baseMeta])
    let ordinary = try fixture.package([.updateProgram, .updateMeta])
    let storage = paths.data.appending(path: "Imported Switch Add-Ons")
    let title: UInt64 = 0x0100000012AB2000
    let direct = try SwitchAddOnImport.update(ordinary, game: base, titleID: title, keys: fixture.keys, paths: paths)
    #expect(direct.archive == ordinary.resolvingSymlinksInPath())
    #expect(!FileManager.default.fileExists(atPath: storage.path))

    let raw = testCompressedContent(startingWith: .updateProgram)
    let source = fixture.folder.appending(path: "Update.nsz")
    let invalid = fixture.folder.appending(path: "Different title.nsz")
    let bytes = switchRepackTable([("program.ncz", raw.0, nil), ("update.cnmt.nca", SwitchIdentificationFixture.Header.updateMeta.data, nil)],
                                  hashed: false)
    try bytes.write(to: source)
    try switchRepackTable([("program.ncz", raw.0, nil), ("other.cnmt.nca", SwitchIdentificationFixture.Header.otherUpdateMeta.data, nil)],
                          hashed: false).write(to: invalid)
    #expect(throws: SwitchUpdateValidation.Issue.wrongUpdateTitle) {
        _ = try SwitchAddOnImport.update(invalid, game: base, titleID: title, keys: fixture.keys, paths: paths)
    }
    let absentKeys = fixture.folder.appending(path: "missing.keys")
    #expect(throws: SwitchDLCArchive.Issue.missingHeaderKey) {
        _ = try SwitchAddOnImport.update(source, game: base, titleID: title, keys: absentKeys, paths: paths)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: storage.path).isEmpty)

    let restored = try SwitchAddOnImport.update(source, game: base, titleID: title, keys: fixture.keys, paths: paths)
    #expect(restored.identification == .matchingUpdate)
    #expect(restored.archive.pathExtension == "nsp")
    #expect(restored.archive.deletingLastPathComponent().deletingLastPathComponent() == storage.resolvingSymlinksInPath())
    #expect(try switchRepackMembers(restored.archive, hashed: false)["program.nca"] == raw.1)
    #expect(try Data(contentsOf: source) == bytes)
    let renamed = fixture.folder.appending(path: "Update duplicate.NSZ")
    try bytes.write(to: renamed)
    let duplicate = try SwitchAddOnImport.update(renamed, game: base, titleID: title, keys: fixture.keys, paths: paths)
    #expect(duplicate.archive == restored.archive)
    #expect(!FileManager.default.fileExists(atPath: paths.importedGamesDirectory.path))
    #expect(!FileManager.default.fileExists(atPath: paths.library.path))
}

@Test
func switchAddOnImportRestoresCartridgeDLCBeforeRegisteringItsContentPaths() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let paths = StudioPaths(data: fixture.folder.appending(path: "Studio"))
    let base = try fixture.package([.baseProgram, .baseMeta])
    let source = fixture.folder.appending(path: "DLC.xcz")
    let raw = testCompressedContent(startingWith: .addOnData)
    let secure = switchRepackTable([("addon.ncz", raw.0, nil)], hashed: true)
    let root = switchRepackTable([("secure", secure, nil)], hashed: true)
    var prefix = Data(repeating: 0, count: 0x10000)
    prefix.replaceSubrange(0x100..<0x104, with: "HEAD".utf8)
    prefix.replaceSubrange(0x130..<0x138, with: switchRepackLE(0x10000, 8))
    prefix.replaceSubrange(0x138..<0x140, with: switchRepackLE(87, 8))
    let original = prefix + root
    try original.write(to: source)

    let title: UInt64 = 0x0100000012AB2000
    let eden = try SwitchAddOnImport.dlc(source, game: base, titleID: title, keys: fixture.keys, requireDLCOnly: true, paths: paths)
    let ryubing = try SwitchAddOnImport.dlc(source, game: base, titleID: title, keys: fixture.keys, requireDLCOnly: false, paths: paths)
    #expect(eden.archive == ryubing.archive)
    #expect(eden.archive.pathExtension == "xci")
    #expect(eden.entries.map(\.titleID) == [0x0100000012AB3001])
    #expect(ryubing.entries.map(\.path) == ["/addon.nca"])
    #expect(try Data(contentsOf: source) == original)
}

@Test
func switchAddOnImportCancellationClearsVerifiedButUnpublishedContent() async throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let source = fixture.folder.appending(path: "Update.nsz")
    let raw = testCompressedContent(startingWith: .updateProgram)
    try switchRepackTable([("program.ncz", raw.0, nil)], hashed: false).write(to: source)
    let storage = fixture.folder.appending(path: "Storage")

    await #expect(throws: CancellationError.self) {
        let work = Task {
            _ = try ROMArchiveImport.prepareSwitchAddOn(source, in: storage) { candidate, compressed in
                #expect(candidate.pathExtension == "nsp" && compressed)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        try await work.value
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: storage.path).isEmpty)
}

private func testCompressedContent(startingWith header: SwitchIdentificationFixture.Header? = nil) -> (Data, Data) {
    let beginning = header?.data ?? Data()
    let rawHeader = beginning + Data(repeating: 0x34, count: 0x4000 - beginning.count)
    let tail = Data(repeating: 0x6a, count: 64)
    let section = switchRepackLE(0x4000, 8) + switchRepackLE(64, 8) + switchRepackLE(1, 8)
        + Data(repeating: 0, count: 40)
    // One Zstandard RLE block with a 64-byte content size.
    let zstd = Data([0x28, 0xb5, 0x2f, 0xfd, 0x20, 64, 3, 2, 0, 0x6a])
    return (rawHeader + Data("NCZSECTN".utf8) + switchRepackLE(1, 8) + section + zstd, rawHeader + tail)
}

private func switchRepackLE(_ value: UInt64, _ bytes: Int) -> Data {
    Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
}

private func switchRepackTable(_ entries: [(String, Data, UInt64?)], hashed: Bool) -> Data {
    var table = Data()
    var names = Data()
    var data = Data()
    for (name, bytes, declaredSize) in entries {
        table += switchRepackLE(UInt64(data.count), 8)
        table += switchRepackLE(declaredSize ?? UInt64(bytes.count), 8)
        table += switchRepackLE(UInt64(names.count), 4)
        let hashedSize = hashed ? min(bytes.count, 0x80) : 0
        table += switchRepackLE(UInt64(hashedSize), 4)
        if hashed {
            table += Data(repeating: 0, count: 8)
            table += Data(SHA256.hash(data: bytes.prefix(hashedSize)))
        }
        names += Data(name.utf8) + [0]
        data += bytes
    }
    return Data((hashed ? "HFS0" : "PFS0").utf8) + switchRepackLE(UInt64(entries.count), 4)
        + switchRepackLE(UInt64(names.count), 4) + Data(repeating: 0, count: 4) + table + names + data
}

private func switchRepackMembers(_ url: URL, hashed: Bool, range: Range<UInt64>? = nil) throws -> [String: Data] {
    let bytes = try Data(contentsOf: url)
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let table = try SwitchContainerInspection.table(in: file, from: range?.lowerBound ?? 0,
                                                    through: range?.upperBound ?? UInt64(bytes.count),
                                                    format: hashed ? .hfs : .pfs)
    return Dictionary(uniqueKeysWithValues: table.entries.map {
        ($0.name, Data(bytes[Int($0.range.lowerBound)..<Int($0.range.upperBound)]))
    })
}

private func withSwitchBackupFolder(_ work: (URL) throws -> Void) throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "switch-backup-tests-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: folder) }
    try work(folder)
}

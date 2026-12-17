import Foundation
import ROMCatalog
import Testing

@Test
func switchUpdateIdentificationUsesPatchMetaAndAcceptsControlOnlyUpdates() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let title: UInt64 = 0x0100000012AB2000
    for headers: [SwitchIdentificationFixture.Header] in [
        [.updateProgram, .updateControl, .updateMeta],
        [.updateControl, .updateMeta],
        [.baseProgram, .baseMeta, .updateProgram, .updateMeta, .addOnData],
    ] {
        let archive = try fixture.package(headers)
        #expect(SwitchUpdateIdentification.inspect(archive, keys: fixture.keys, baseTitleID: title) == .matchingUpdate)
        #expect(try SwitchDLCArchive.containsUpdate(archive, keys: fixture.keys, baseTitleID: title))
    }

    let wrong = try fixture.package([.otherProgram, .otherUpdateMeta])
    #expect(SwitchUpdateIdentification.inspect(wrong, keys: fixture.keys, baseTitleID: title) == .otherTitle)
    let mixed = try fixture.package([.updateProgram, .updateMeta, .otherUpdateMeta])
    #expect(SwitchUpdateIdentification.inspect(mixed, keys: fixture.keys, baseTitleID: title) == .mixedTitles)
    #expect(try !SwitchDLCArchive.containsUpdate(mixed, keys: fixture.keys, baseTitleID: title))
}

@Test
func switchUpdateIdentificationDistinguishesDifferentLocalFilesAndUnavailableKeys() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let title: UInt64 = 0x0100000012AB2000
    for (headers, status): ([SwitchIdentificationFixture.Header], SwitchUpdateIdentification) in [
        ([.baseProgram, .baseMeta], .baseGame),
        ([.addOnData], .addOnOnly),
        ([.updateProgram, .updateControl], .missingUpdate),
    ] {
        let archive = try fixture.package(headers)
        #expect(SwitchUpdateIdentification.inspect(archive, keys: fixture.keys, baseTitleID: title) == status)
        #expect(SwitchUpdateIdentification.inspect(archive, baseTitleID: title) == .missingHeaderKey)
    }
    let patch = try fixture.package([.updateMeta, .updateControl])
    let differentKeys = fixture.folder.appending(path: "different.keys")
    try Data(("header_key = " + String(repeating: "42", count: 32)).utf8).write(to: differentKeys)
    #expect(SwitchUpdateIdentification.inspect(patch, keys: differentKeys, baseTitleID: title) == .unreadable)
    #expect(SwitchUpdateIdentification.inspect(patch, keys: fixture.keys, baseTitleID: title | 0x800) == .unreadable)
    let empty = fixture.folder.appending(path: "Empty.nsp")
    try SwitchIdentificationFixture.package([("readme.txt", Data("No content metadata".utf8))]).write(to: empty)
    #expect(SwitchUpdateIdentification.inspect(empty, baseTitleID: title) == .missingUpdate)
    try Data(contentsOf: patch).dropLast().write(to: patch)
    #expect(SwitchUpdateIdentification.inspect(patch, keys: fixture.keys, baseTitleID: title) == .unreadable)
}

@Test
func switchUpdateIdentificationIgnoresXCIConsoleFirmwareWhenInspectingEmbeddedUpdates() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let title: UInt64 = 0x0100000012AB2000
    let firmware = SwitchIdentificationFixture.package([("firmware.cnmt.nca", SwitchIdentificationFixture.Header.systemMeta.data)], hashed: true)
    let gameContent: [SwitchIdentificationFixture.Header] = [.baseProgram, .baseMeta, .updateControl, .updateMeta]
    let secure = SwitchIdentificationFixture.package(gameContent.enumerated().map { ("\($0.offset).nca", $0.element.data) }, hashed: true)
    let root = SwitchIdentificationFixture.package([("update", firmware), ("secure", secure)], hashed: true)
    let rootHeaderSize = root.count - firmware.count - secure.count
    var header = Data(repeating: 0, count: 0x200)
    header.replaceSubrange(0x100..<0x104, with: "HEAD".utf8)
    header.replaceSubrange(0x130..<0x138, with: SwitchIdentificationFixture.littleEndian(0x200, count: 8))
    header.replaceSubrange(0x138..<0x140, with: SwitchIdentificationFixture.littleEndian(UInt64(rootHeaderSize), count: 8))
    let xci = fixture.folder.appending(path: "Embedded software update.xci")
    try (header + root).write(to: xci)
    #expect(SwitchUpdateIdentification.inspect(xci, keys: fixture.keys, baseTitleID: title) == .matchingUpdate)
    #expect(SwitchGameIdentification.inspect(xci, keys: fixture.keys).status == .baseGame)
}

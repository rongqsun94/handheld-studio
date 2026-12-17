import Foundation
import ROMCatalog
import Testing

@Test
func switchGameIdentificationRequiresMatchingBaseProgramAndMetadata() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }

    let base = try fixture.package([.baseProgram, .baseMeta, .alternateProgram, .updateProgram, .updateMeta])
    let confirmed = SwitchGameIdentification.inspect(base, keys: fixture.keys)
    #expect(confirmed.status == .baseGame)
    #expect(confirmed.titleID == "0100000012AB2000")

    let update = try fixture.package([.updateProgram, .updateMeta])
    #expect(SwitchGameIdentification.inspect(update, keys: fixture.keys).status == .noBaseGame)
    #expect(try SwitchDLCArchive.baseTitleID(update, keys: fixture.keys) == "0100000012AB2000")

    let baseProgramWithPatchMeta = try fixture.package([.baseProgram, .updateMeta])
    let patch = SwitchGameIdentification.inspect(baseProgramWithPatchMeta, keys: fixture.keys)
    #expect(patch.status == .noBaseGame)
    #expect(patch.titleID == nil)

    let foreignProgram = try fixture.package([.baseProgram, .baseMeta, .otherProgram])
    #expect(SwitchGameIdentification.inspect(foreignProgram, keys: fixture.keys).status == .ambiguous)
    let foreignMetadata = try fixture.package([.baseProgram, .baseMeta, .otherMeta])
    #expect(SwitchGameIdentification.inspect(foreignMetadata, keys: fixture.keys).status == .ambiguous)
}

@Test
func switchGameIdentificationDistinguishesProgramOnlyMissingKeysAndUnreadableFiles() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }

    let archive = fixture.folder.appending(path: "Secondary Program.nca")
    try SwitchIdentificationFixture.Header.alternateProgram.data.write(to: archive)
    let advisory = SwitchGameIdentification.inspect(archive, keys: fixture.keys)
    #expect(advisory.status == .programOnly)
    #expect(advisory.titleID == "0100000012AB2001")

    let programPackage = try fixture.package([.baseProgram])
    #expect(SwitchGameIdentification.inspect(programPackage, keys: fixture.keys).status == .programOnly)
    let multiProgramWithoutMetadata = try fixture.package([.baseProgram, .alternateProgram])
    #expect(SwitchGameIdentification.inspect(multiProgramWithoutMetadata, keys: fixture.keys).status == .ambiguous)

    let keysAbsent = SwitchGameIdentification.inspect(programPackage)
    #expect(keysAbsent.status == .missingHeaderKey)
    #expect(keysAbsent.titleID == nil)

    let wrongKeys = fixture.folder.appending(path: "wrong.keys")
    try Data(("header_key = " + String(repeating: "12", count: 32)).utf8).write(to: wrongKeys)
    let keyedFailure = SwitchGameIdentification.inspect(programPackage, keys: wrongKeys)
    #expect(keyedFailure.status == .unreadable)
    #expect(keyedFailure.titleID == nil)

    try Data("header_key = invalid".utf8).write(to: wrongKeys)
    #expect(SwitchGameIdentification.inspect(programPackage, keys: wrongKeys).status == .missingHeaderKey)

    try Data(contentsOf: programPackage).dropLast().write(to: programPackage)
    #expect(SwitchGameIdentification.inspect(programPackage).status == .unreadable)
}

@Test
func switchGameIdentificationReadsStandaloneProgramMetadataWithoutKeys() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let standalone = fixture.folder.appending(path: "Original ExeFS.nsp")
    var metadata = Data(repeating: 0, count: 0xC0)
    metadata.replaceSubrange(0..<4, with: "META".utf8)
    metadata[0x70] = 0x80
    metadata[0x74] = 0x40
    metadata.replaceSubrange(0x80..<0x84, with: "ACI0".utf8)
    metadata.replaceSubrange(0x90..<0x98, with: SwitchIdentificationFixture.littleEndian(0x0100000012AB2001, count: 8))
    try SwitchIdentificationFixture.package([("main", Data("NSO0".utf8)), ("main.npdm", metadata)]).write(to: standalone)

    let identified = SwitchGameIdentification.inspect(standalone)
    #expect(identified.status == .standaloneProgram)
    #expect(identified.titleID == "0100000012AB2001")
    #expect(SwitchGameIdentification.inspect(fixture.folder.appending(path: "Game.nds")).status == .unsupported)
}

struct SwitchIdentificationFixture {
    enum Header: String {
        // Independent OpenSSL AES test vectors for sector 1 of synthetic NCA3 headers.
        case baseProgram = "d518dd4ecad6cf2144929e38286603ab14a67d4edb508bca9c1e25fc96291b40"
        case baseMeta = "c49ab3eda9a38044c30b6a29b20e769914a67d4edb508bca9c1e25fc96291b40"
        case alternateProgram = "d518dd4ecad6cf2144929e38286603ab49f895fb05a3ca941f61b950aa95e674"
        case updateProgram = "d518dd4ecad6cf2144929e38286603abdd93589d14b214522c9d047ca0004fda"
        case updateControl = "e918e879de7acea289908db357543fa2dd93589d14b214522c9d047ca0004fda"
        case updateMeta = "c49ab3eda9a38044c30b6a29b20e7699dd93589d14b214522c9d047ca0004fda"
        case addOnMeta = "c49ab3eda9a38044c30b6a29b20e7699d8461b8a20111f60daa83e1f43ec06a8"
        case addOnData = "e6ad712dbc7c352c6fb58bcdfde77e28d8461b8a20111f60daa83e1f43ec06a8"
        case otherProgram = "d518dd4ecad6cf2144929e38286603ab8e92d64010530f77b7bf34de7c006472"
        case otherMeta = "c49ab3eda9a38044c30b6a29b20e76998e92d64010530f77b7bf34de7c006472"
        case otherUpdateMeta = "c49ab3eda9a38044c30b6a29b20e76997f7be8d8e3afad7fcf4a6848ee7337c6"
        case systemMeta = "c49ab3eda9a38044c30b6a29b20e76991f9f4c9c67d16c5f296429f49921bc5c"

        var data: Data {
            let bytes = stride(from: 0, to: rawValue.count, by: 2).map { offset in
                UInt8(rawValue.dropFirst(offset).prefix(2), radix: 16)!
            }
            var archive = Data(repeating: 0, count: 0xC00)
            archive.replaceSubrange(0x200..<0x220, with: bytes)
            return archive
        }
    }

    let folder: URL
    var keys: URL { folder.appending(path: "fixture.keys") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SwitchIdentification-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(("header_key = " + String(repeating: "00", count: 32)).utf8).write(to: keys)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    func package(_ headers: [Header]) throws -> URL {
        let path = folder.appending(path: "\(UUID()).nsp")
        try Self.package(headers.enumerated().map { ("\($0.offset).nca", $0.element.data) }).write(to: path)
        return path
    }

    static func package(_ entries: [(String, Data)], hashed: Bool = false) -> Data {
        var index = Data()
        var names = Data()
        var payload = Data()
        for (name, bytes) in entries {
            index.append(contentsOf: littleEndian(UInt64(payload.count), count: 8))
            index.append(contentsOf: littleEndian(UInt64(bytes.count), count: 8))
            index.append(contentsOf: littleEndian(UInt64(names.count), count: 4))
            index.append(Data(repeating: 0, count: hashed ? 44 : 4))
            names.append(contentsOf: name.utf8)
            names.append(0)
            payload.append(bytes)
        }
        var header = Data((hashed ? "HFS0" : "PFS0").utf8)
        header.append(contentsOf: littleEndian(UInt64(entries.count), count: 4))
        header.append(contentsOf: littleEndian(UInt64(names.count), count: 4))
        header.append(contentsOf: [0, 0, 0, 0])
        return header + index + names + payload
    }

    static func littleEndian(_ value: UInt64, count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}

import Foundation
import ModernPlatforms
import ROMCatalog
import Testing
import ZstdDecoder
@testable import HandheldStudio

@Test
func compressedThreeDSInspectionChecksRealPayloadAndSeekFrames() throws {
    let root = try makeThreeDSCompressionTestFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let plain = root.appending(path: "Sample.3dsx")
    let packed = root.appending(path: "Sample.Z3DSX")
    let payload = threeDSXCompressionTestPayload()
    let wrapped = makeThreeDSCompressionTestImage(payload, magic: Data("3DSX".utf8))
    try payload.write(to: plain)
    try wrapped.write(to: packed)
    #expect(try ThreeDSFile.contentDigest(at: packed) == ThreeDSFile.contentDigest(at: plain))
    #expect(ROMInspection.inspect(packed)?.header == .valid)
    let inspection = try #require(ThreeDSGameInspection.inspect(packed))
    #expect(inspection.status == .clearExecutable)
    #expect(inspection.isCompressed == true)
    #expect(try ModernLauncher.launchArguments(for: packed, engine: .azahar) == [packed.path])

    let wrongKind = root.appending(path: "Sample.zcci")
    try wrapped.write(to: wrongKind)
    #expect(ROMInspection.inspect(wrongKind)?.header == .invalid)
    try makeThreeDSCompressionTestImage(payload, magic: Data("NCSD".utf8)).write(to: wrongKind)
    #expect(ThreeDSGameInspection.inspect(wrongKind)?.status == .invalid)

    var invalid = wrapped
    invalid[16] ^= 1
    try invalid.write(to: packed)
    #expect(ThreeDSGameInspection.inspect(packed)?.status == .invalid)
    #expect(throws: ModernLaunchError.self) { try ModernLauncher.launchArguments(for: packed, engine: .azahar) }

    invalid = wrapped
    // First checksum in the seek table, after the skippable frame header and two size fields.
    let entryCount = Int(wrapped[wrapped.count - 9])
    invalid[wrapped.count - 9 - 12 * entryCount + 8] ^= 1
    try invalid.write(to: packed)
    #expect(ThreeDSGameInspection.inspect(packed)?.issue == .invalidContent)

    try wrapped.dropLast().write(to: packed)
    #expect(ROMInspection.inspect(packed)?.header == .invalid)
}

@Test @MainActor
func switchingThreeDSCompressionKeepsTheExistingGameAndRejectsDifferentContent() async throws {
    let root = try makeThreeDSCompressionTestFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "Original.3dsx")
    let packed = root.appending(path: "Packed.z3dsx")
    let wrong = root.appending(path: "Different.z3dsx")
    let payload = threeDSXCompressionTestPayload()
    try payload.write(to: source)
    try makeThreeDSCompressionTestImage(payload, magic: Data("3DSX".utf8)).write(to: packed)
    var modified = payload
    modified[modified.count - 1] = 1
    try makeThreeDSCompressionTestImage(modified, magic: Data("3DSX".utf8)).write(to: wrong)

    let library = Library(paths: StudioPaths(data: root.appending(path: "Library")))
    let original = try #require(try library.insert([source]))
    try library.setThreeDSResolution(.triple, for: original)
    await #expect(throws: (any Error).self) { try await library.switchThreeDSRepresentation(of: original, to: wrong) }
    #expect(library.selection?.url == original.url)
    try await library.switchThreeDSRepresentation(of: original, to: packed)
    let changed = try #require(library.selection)
    #expect(changed.id == original.id)
    #expect(changed.url == packed.resolvingSymlinksInPath())
    #expect(changed.threeDSResolution == .triple)
    #expect(library.games.count == 1)
    let rawDigest = try ThreeDSFile.backupDigests(at: source)
    let compressedDigest = try ThreeDSFile.backupDigests(at: packed)
    #expect(rawDigest.file == compressedDigest.content)
    #expect(compressedDigest.file != compressedDigest.content)
    let identity = try #require(changed.threeDSBackupIdentity)
    #expect(identity.alternateDigests(current: compressedDigest.file.description, isCompressed: true) == [rawDigest.file.description])
    #expect(identity.alternateDigests(current: rawDigest.file.description, isCompressed: false) == [compressedDigest.file.description])
    #expect(identity.alternateDigests(current: "unknown", isCompressed: false).isEmpty)
    #expect(identity.alternateDigests(current: "unknown", isCompressed: true).isEmpty)
    try await library.switchThreeDSRepresentation(of: changed, to: source)
    #expect(library.selection?.id == original.id)
    #expect(library.selection?.url == original.url)
    #expect(Library(paths: library.paths).games.first?.threeDSBackupIdentity == identity)
    #expect(try Data(contentsOf: source) == payload)

    let relaunched = try #require(library.selection)
    try Data([1]).write(to: source.appendingPathExtension("romfs"))
    try await library.switchThreeDSRepresentation(of: relaunched, to: packed)
    #expect(library.selection?.url == packed.resolvingSymlinksInPath())
    #expect(library.selection?.threeDSBackupIdentity == nil)
}

func makeThreeDSCompressionTestFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "3DS Compression \(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

func makeThreeDSCompressionTestImage(_ payload: Data, magic: Data, frameLength: Int = 42) -> Data {
    // Independent raw-block Zstd frames keep the framing test fixtures small and reproducible.
    var stream = Data()
    var entries = Data()
    for offset in stride(from: 0, to: payload.count, by: frameLength) {
        let bytes = Data(payload[offset..<min(offset + frameLength, payload.count)])
        let frame = le(0xfd2fb528, count: 4) + [0xa0] + le(UInt64(bytes.count), count: 4)
            + le(UInt64(bytes.count << 3 | 1), count: 3) + bytes
        let checksum = bytes.withUnsafeBytes { hs_zstd_seek_checksum($0.baseAddress, $0.count) }
        entries += le(UInt64(frame.count), count: 4) + le(UInt64(bytes.count), count: 4) + le(UInt64(checksum), count: 4)
        stream += frame
    }
    stream += le(0x184d2a5e, count: 4) + le(UInt64(entries.count + 9), count: 4) + entries
    stream += le(UInt64(entries.count / 12), count: 4) + [0x80] + le(0x8f92eab1, count: 4)
    return Data("Z3DS".utf8) + magic + [1, 0] + le(32, count: 2) + le(0, count: 4)
        + le(UInt64(stream.count), count: 8) + le(UInt64(payload.count), count: 8) + stream
}

private func threeDSXCompressionTestPayload() -> Data {
    var bytes = Data(repeating: 0, count: 0x2c + 24 + 8)
    bytes.replaceSubrange(0..<4, with: "3DSX".utf8)
    bytes[4] = 0x2c
    bytes[6] = 8
    bytes[16] = 8
    return bytes
}

private func le(_ value: UInt64, count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
}

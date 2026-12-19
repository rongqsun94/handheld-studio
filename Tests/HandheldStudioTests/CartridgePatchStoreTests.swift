import Foundation
import Testing
@testable import HandheldStudio

@Test
func cartridgePatchStoreRejectsTamperedPublishedBytes() throws {
    let fixture = try CartridgePatchStoreFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let patch = try fixture.patch(named: "Example.ips")
    let output = try CartridgePatchImport.prepare(source: fixture.game, patch: patch, in: fixture.destination).url
    var bytes = try Data(contentsOf: output)
    bytes[0x200] ^= 0xff
    try bytes.write(to: output)

    #expect(throws: StudioError.self) {
        try CartridgePatchImport.prepare(source: fixture.game, patch: patch, in: fixture.destination)
    }
    #expect(try Data(contentsOf: output) == bytes)
    #expect(try fixture.publishedEntries() == [output.deletingLastPathComponent().lastPathComponent])
}

@Test
func cartridgePatchStorePublishesOneResultForConcurrentAlternateNames() async throws {
    let fixture = try CartridgePatchStoreFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let game = fixture.game
    let destination = fixture.destination
    let firstPatch = try fixture.patch(named: "First.ips")
    let secondPatch = try fixture.patch(named: "Second.ips")

    async let first = CartridgePatchImport.prepare(source: game, patch: firstPatch, in: destination)
    async let second = CartridgePatchImport.prepare(source: game, patch: secondPatch, in: destination)
    let (firstOutput, secondOutput) = try await (first, second)
    let left = firstOutput.url
    let right = secondOutput.url

    #expect(left == right)
    #expect(left.lastPathComponent == "Source [First].gb" || left.lastPathComponent == "Source [Second].gb")
    #expect(try fixture.publishedEntries() == [left.deletingLastPathComponent().lastPathComponent])
    #expect(try Data(contentsOf: left)[0x200] == 0x80)
}

@Test
func cartridgePatchStoreRejectsAnIPSWrongBaseAndRecordsVerifiedProvenance() throws {
    let fixture = try CartridgePatchStoreFixture()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let patch = try fixture.patch(named: "Translation.ips")
    let input = try Data(contentsOf: fixture.game.url)
    let sourceSHA256 = try CartridgePatchChecksum.Algorithm.sha256.digest { try $0(input) }
    let mismatch = try CartridgePatchChecksum.parse(String(repeating: "A", count: 64))
    #expect(throws: CartridgePatchChecksum.Issue.mismatch(algorithm: .sha256, actual: sourceSHA256)) {
        try CartridgePatchImport.prepare(source: fixture.game, patch: patch, in: fixture.destination, verifying: mismatch)
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))

    let sourceCRC = try CartridgePatchChecksum.Algorithm.crc32.digest { try $0(input) }
    let expected = try CartridgePatchChecksum.parse("0x" + sourceCRC.lowercased())
    let prepared = try CartridgePatchImport.prepare(source: fixture.game, patch: patch, in: fixture.destination, verifying: expected)
    let result = try Data(contentsOf: prepared.url)
    #expect(prepared.receipt.expectedBase == expected)
    #expect(prepared.receipt.baseSHA256 == sourceSHA256)
    #expect(prepared.receipt.resultSHA256 == (try CartridgePatchChecksum.Algorithm.sha256.digest { try $0(result) }))
    #expect(prepared.receipt.baseSHA256 != prepared.receipt.resultSHA256)
    #expect(try Data(contentsOf: fixture.game.url) == input)
}

private struct CartridgePatchStoreFixture {
    let directory: URL
    let game: Game

    var destination: URL { directory.appendingPathComponent("Patched Games") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let source = directory.appendingPathComponent("Source.gb")
        var bytes = Data(repeating: 0, count: 32 * 1024)
        bytes[0x14d] = bytes[0x134...0x14c].reduce(UInt8(0)) { $0 &- $1 &- 1 }
        try bytes.write(to: source)
        game = Game(id: UUID(), url: source, platform: .gb)
    }

    func patch(named name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let bytes = Data("PATCH".utf8) + Data([0, 2, 0, 0, 1, 0x80]) + Data("EOF".utf8)
        try bytes.write(to: url)
        return url
    }

    func publishedEntries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent(game.id.uuidString).path)
    }
}

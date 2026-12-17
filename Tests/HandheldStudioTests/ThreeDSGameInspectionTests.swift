import Foundation
import ROMCatalog
import Testing

@Test
func threeDSGameInspectionReadsNCCHAndTrimmedNCSD() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "3ds-inspection-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }

    var application = Data(repeating: 0, count: 0xE00)
    application.replaceSubrange(0x100..<0x104, with: "NCCH".utf8)
    application[0x104] = 7
    application[0x112] = 2
    application.replaceSubrange(0x118..<0x120, with: [0x00, 0xE5, 0x32, 0, 0, 0, 4, 0])
    application.replaceSubrange(0x150..<0x15A, with: "CTR-P-TEST".utf8)
    application[0x181] = 4
    application[0x18D] = 2
    application[0x18F] = 4
    application[0x1A0] = 5
    application[0x1A4] = 2
    application[0x20E] = 3
    application.replaceSubrange(0xA00..<0xA05, with: ".code".utf8)
    application[0xA0C] = 16
    let raw = root.appending(path: "game.cxi")
    try application.write(to: raw)
    let clear = try #require(ThreeDSGameInspection.inspect(raw))
    #expect(clear.format == .ncch)
    #expect(clear.status == .clearExecutable)
    #expect(clear.titleID == "000400000032E500")
    #expect(clear.productCode == "CTR-P-TEST")
    #expect(clear.containerVersion == 2)
    #expect(clear.revision == 3)
    #expect(clear.isEncrypted == false)

    var cartridge = Data(repeating: 0, count: 0x400)
    cartridge.replaceSubrange(0x100..<0x104, with: "NCSD".utf8)
    cartridge[0x104] = 32
    cartridge[0x120] = 2
    cartridge[0x124] = 7
    cartridge.append(application)
    let card = root.appending(path: "game.3ds")
    try cartridge.write(to: card)
    let trimmed = try #require(ThreeDSGameInspection.inspect(card))
    #expect(trimmed.format == .ncsd)
    #expect(trimmed.status == .clearExecutable)
    #expect(trimmed.titleID == clear.titleID)

    for (suffix, bytes, magic) in [("zcci", cartridge, "NCSD"), ("z3ds", cartridge, "NCSD"),
                                  ("zcxi", application, "NCCH")] {
        let compressedFile = root.appending(path: "game.\(suffix)")
        try makeThreeDSCompressionTestImage(bytes, magic: Data(magic.utf8), frameLength: 263).write(to: compressedFile)
        let compressed = try #require(ThreeDSGameInspection.inspect(compressedFile))
        #expect(compressed.isCompressed == true)
        #expect(compressed.status == .clearExecutable)
        #expect(compressed.titleID == clear.titleID)
        #expect(compressed.productCode == clear.productCode)
        #expect(compressed.revision == clear.revision)
        #expect(ThreeDSUpdateArchive.baseTitleID(for: compressedFile) == 0x000400000032E500)
    }

    cartridge[0x400 + 0x18F] = 0
    try cartridge.write(to: card)
    let encrypted = try #require(ThreeDSGameInspection.inspect(card))
    #expect(encrypted.status == .encryptedExecutable)
    #expect(encrypted.isEncrypted == true)
    #expect(encrypted.titleID == clear.titleID)
    #expect(encrypted.revision == nil)

    try cartridge.dropLast().write(to: card)
    let truncated = try #require(ThreeDSGameInspection.inspect(card))
    #expect(truncated.status == .invalid)
    #expect(truncated.issue == .truncated)

    application[0x18D] = 1
    try application.write(to: raw)
    #expect(ThreeDSGameInspection.inspect(raw)?.status == .nonExecutable)
    application[0x18D] = 2
    application[0xA0D] = 2
    try application.write(to: raw)
    #expect(ThreeDSGameInspection.inspect(raw)?.issue == .invalidContent)
}

@Test
func threeDSGameInspectionChecksHomebrewAndDefersBundles() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "3ds-homebrew-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }

    var homebrew = Data(repeating: 0, count: 0x2C + 3 * 8 + 8)
    homebrew.replaceSubrange(0..<4, with: "3DSX".utf8)
    homebrew[4] = 0x2C
    homebrew[6] = 8
    homebrew[16] = 8
    let path = root.appending(path: "sample.3dsx")
    try homebrew.write(to: path)
    #expect(ThreeDSGameInspection.inspect(path)?.status == .clearExecutable)
    homebrew[0x2C] = 1
    try homebrew.write(to: path)
    #expect(ThreeDSGameInspection.inspect(path)?.issue == .truncated)

    let bundle = root.appending(path: "sample.bcci")
    try Data("test bundle".utf8).write(to: bundle)
    #expect(ThreeDSGameInspection.inspect(bundle)?.status == .managedByEngine)
    #expect(ThreeDSGameInspection.inspect(root.appending(path: "sample.nds")) == nil)
}

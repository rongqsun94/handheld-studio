import CryptoKit
import Foundation
import ModernPlatforms
import ROMCatalog
import Testing
@testable import HandheldStudio

@Test
func threeDSArchiveIssuesCarryCodesAndDisplayAtTheAppBoundary() {
    let installIssue = ThreeDSApplicationArchive.Issue.encrypted
    let updateIssue = ThreeDSUpdateArchive.Issue.hashMismatch
    let error: Error = installIssue

    #expect(!(error is LocalizedError))
    #expect(installIssue.rawValue == "encrypted")
    #expect(updateIssue.rawValue == "hashMismatch")
    #expect(RuntimeAlerts.message(for: error) == "请选择已完整解密的 3DS CIA。")
    #expect(RuntimeAlerts.message(for: updateIssue) == "CIA 内容的 SHA-256 校验失败。请检查备份文件。")
}

@Test
func threeDSGameInspectionClassifiesCIATitleRolesAndEncryption() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "cia-inspection-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let package = root.appending(path: "game.cia")

    try CIAUpdateFixture(category: 0x00040000).bytes.write(to: package)
    let base = try #require(ThreeDSGameInspection.inspect(package))
    #expect(base.format == .cia)
    #expect(base.status == .installableApplication)
    #expect(base.titleID == "000400000F57A400")
    #expect(base.titleVersion == 42)
    #expect(base.isEncrypted == false)

    for category: UInt64 in [0x0004000E, 0x0004008C] {
        try CIAUpdateFixture(category: category).bytes.write(to: package)
        #expect(ThreeDSGameInspection.inspect(package)?.status == .updateOrAddOn)
    }
    try CIAUpdateFixture(category: 0x00040000, mainFlags: 1).bytes.write(to: package)
    #expect(ThreeDSGameInspection.inspect(package)?.isEncrypted == true)

    var innerEncrypted = CIAUpdateFixture(category: 0x00040000).bytes
    innerEncrypted[innerEncrypted.count - 0xC00 + 0x18F] = 0
    try innerEncrypted.write(to: package)
    #expect(ThreeDSGameInspection.inspect(package)?.isEncrypted == true)
    try innerEncrypted.dropLast().write(to: package)
    #expect(ThreeDSGameInspection.inspect(package)?.status == .invalid)
}

@Test
func threeDSUpdateArchiveRejectsWrongIdentityEncryptionAndTampering() throws {
    let fixture = CIAUpdateFixture()
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "cia-validator-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let package = root.appending(path: "patch.cia")

    try fixture.bytes.write(to: package)
    #expect(throws: ThreeDSUpdateArchive.Issue.wrongTitle) {
        try ThreeDSUpdateArchive.inspect(package, baseTitleID: fixture.baseID ^ 0x100)
    }
    try CIAUpdateFixture(category: 0x0004008C).bytes.write(to: package)
    #expect(throws: ThreeDSUpdateArchive.Issue.notUpdate) {
        try ThreeDSUpdateArchive.inspect(package, baseTitleID: fixture.baseID)
    }
    try CIAUpdateFixture(mainFlags: 1).bytes.write(to: package)
    #expect(throws: ThreeDSUpdateArchive.Issue.encrypted) {
        try ThreeDSUpdateArchive.inspect(package, baseTitleID: fixture.baseID)
    }

    var broken = fixture.bytes
    broken[fixture.metadataOffset + 0x140 + 0xA4] ^= 1
    try broken.write(to: package)
    #expect(throws: ThreeDSUpdateArchive.Issue.invalidMetadata) {
        try ThreeDSUpdateArchive.inspect(package, baseTitleID: fixture.baseID)
    }

    try fixture.bytes.write(to: package)
    let update = try ThreeDSUpdateArchive.inspect(package, baseTitleID: fixture.baseID)
    var corrupted = fixture.bytes
    corrupted[corrupted.count - 1] ^= 1
    try corrupted.write(to: package)
    let emptyStage = root.appending(path: "content", directoryHint: .isDirectory)
    try files.createDirectory(at: emptyStage, withIntermediateDirectories: false)
    #expect(throws: ThreeDSUpdateArchive.Issue.hashMismatch) { try update.extract(to: emptyStage) }
    #expect(try files.contentsOfDirectory(atPath: emptyStage.path).isEmpty)
}

@Test(arguments: [false, true])
func threeDSUpdateArchiveUsesNativeOptionalContentLayout(compressed: Bool) throws {
    let fixture = CIAUpdateFixture()
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "cia-layout-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let package = root.appending(path: compressed ? "patch.zcia" : "patch.cia")
    let bytes = compressed
        ? makeThreeDSCompressionTestImage(fixture.bytes, magic: Data([67, 73, 65, 0]), frameLength: 1024)
        : fixture.bytes
    try bytes.write(to: package)
    #expect(ThreeDSGameInspection.inspect(package)?.status == .updateOrAddOn)
    #expect(ROMInspection.inspect(package)?.header == .installedByEngine)
    #expect(throws: ModernLaunchError.self) { try ModernLauncher.launchArguments(for: package, engine: .azahar) }
    let update = try ThreeDSUpdateArchive.inspect(package, baseTitleID: fixture.baseID)
    let stage = root.appending(path: "content", directoryHint: .isDirectory)
    try update.extract(to: stage)
    let metadata = try ThreeDSUpdateArchive.installedMetadata(stage.appending(path: "00000000.tmd"),
                                                              updateTitleID: update.updateTitleID)
    #expect(metadata.version == 42)
    #expect(metadata.fingerprint == update.fingerprint)
    #expect(metadata.mainRelativePath == "00000000/00001000.app")
    #expect(metadata.mainSize == 0x600)
    #expect(try Data(contentsOf: stage.appending(path: metadata.mainRelativePath)) == fixture.main)
    #expect(files.fileExists(atPath: stage.appending(path: "00000000/00002000.app").path))
    #expect(throws: ThreeDSUpdateArchive.Issue.invalidDestination) { try update.extract(to: stage) }
}

@Test(arguments: [false, true])
func threeDSApplicationArchiveExtractsVerifiedBaseAndDemoContents(compressed: Bool) throws {
    let files = FileManager.default
    let root = try makeThreeDSCompressionTestFolder()
    defer { try? files.removeItem(at: root) }
    for category: UInt64 in [0x00040000, 0x00040002] {
        let fixture = CIAUpdateFixture(category: category, includesAuxiliary: compressed, mainSize: 0x100400)
        let package = root.appending(path: "\(category).\(compressed ? "zcia" : "cia")")
        let payload = compressed
            ? makeThreeDSCompressionTestImage(fixture.bytes, magic: Data([67, 73, 65, 0]), frameLength: 32_768)
            : fixture.bytes
        try payload.write(to: package)
        let archive = try ThreeDSApplicationArchive.inspect(package)
        #expect(archive.titleID == category << 32 | (fixture.baseID & 0xffff_ffff))
        #expect(archive.version == 42)
        #expect(archive.programSize == fixture.main.count)
        #expect(archive.programHash == SHA256.hash(data: fixture.main).map { String(format: "%02x", $0) }.joined())
        #expect(archive.mainRelativePath == (compressed ? "00000000/00001000.app" : "00001000.app"))
        let stage = root.appending(path: "content-\(category)", directoryHint: .isDirectory)
        try archive.extract(to: stage)
        let metadata = try ThreeDSUpdateArchive.installedMetadata(stage.appending(path: "00000000.tmd"),
                                                                  updateTitleID: archive.titleID)
        #expect(metadata.mainRelativePath == archive.mainRelativePath)
        #expect(metadata.fingerprint == archive.fingerprint)
        #expect(try Data(contentsOf: stage.appending(path: archive.mainRelativePath)) == fixture.main)
        #expect(files.fileExists(atPath: stage.appending(path: "00000000/00002000.app").path) == compressed)
        #expect(try Data(contentsOf: package) == payload)
        #expect(throws: ThreeDSApplicationArchive.Issue.invalidDestination) { try archive.extract(to: stage) }
    }
}

@Test
func threeDSApplicationArchiveRejectsOtherTitlesAndPreservesFailedStage() throws {
    let files = FileManager.default
    let root = try makeThreeDSCompressionTestFolder()
    defer { try? files.removeItem(at: root) }
    let package = root.appending(path: "base.cia")
    let stage = root.appending(path: "empty", directoryHint: .isDirectory)
    try files.createDirectory(at: stage, withIntermediateDirectories: false)

    for category: UInt64 in [0x0004000E, 0x0004008C, 0x00040010] {
        try CIAUpdateFixture(category: category).bytes.write(to: package)
        #expect(throws: ThreeDSApplicationArchive.Issue.notApplication) { try ThreeDSApplicationArchive.inspect(package) }
    }

    let fixture = CIAUpdateFixture(category: 0x00040000)
    try CIAUpdateFixture(category: 0x00040000, mainFlags: 1).bytes.write(to: package)
    #expect(throws: ThreeDSApplicationArchive.Issue.encrypted) { try ThreeDSApplicationArchive.inspect(package) }
    try CIAUpdateFixture(category: 0x00040000, mainTitleID: fixture.baseID ^ 0x100).bytes.write(to: package)
    #expect(throws: ThreeDSApplicationArchive.Issue.wrongTitle) { try ThreeDSApplicationArchive.inspect(package) }
    try CIAUpdateFixture(category: 0x00040000, auxiliaryTitleID: fixture.baseID ^ 0x100).bytes.write(to: package)
    #expect(throws: ThreeDSApplicationArchive.Issue.wrongTitle) { try ThreeDSApplicationArchive.inspect(package) }

    var changed = fixture.bytes
    changed[fixture.contentOffset + 0x18F] = 0
    try changed.write(to: package)
    #expect(throws: ThreeDSApplicationArchive.Issue.encrypted) { try ThreeDSApplicationArchive.inspect(package) }
    try fixture.bytes.dropLast().write(to: package)
    #expect(throws: ThreeDSApplicationArchive.Issue.invalidArchive) { try ThreeDSApplicationArchive.inspect(package) }

    try fixture.bytes.write(to: package)
    let archive = try ThreeDSApplicationArchive.inspect(package)
    let link = root.appending(path: "linked-content", directoryHint: .isDirectory)
    try files.createSymbolicLink(at: link, withDestinationURL: stage)
    #expect(throws: ThreeDSApplicationArchive.Issue.invalidDestination) { try archive.extract(to: link) }

    changed = fixture.bytes
    changed[changed.count - 1] ^= 1
    try changed.write(to: package)
    #expect(throws: ThreeDSApplicationArchive.Issue.hashMismatch) { try archive.extract(to: stage) }
    #expect(try files.contentsOfDirectory(atPath: stage.path).isEmpty)
    #expect(try Data(contentsOf: package) == changed)
}

struct CIAUpdateFixture {
    let baseID: UInt64 = 0x000400000F57A400
    let metadataOffset: Int
    let contentOffset: Int
    let bytes: Data
    let main: Data

    init(category: UInt64 = 0x0004000E, mainFlags: UInt64 = 0, mainTitleID: UInt64? = nil,
         auxiliaryTitleID: UInt64? = nil, includesAuxiliary: Bool = true, mainSize: Int = 0x600) {
        let titleID = (category << 32) | (baseID & 0xffff_ffff)
        var application = Data(repeating: 0, count: mainSize)
        application.replaceSubrange(0x100..<0x104, with: "NCCH".utf8)
        application.put(UInt64(mainSize / 0x200), at: 0x104, count: 4, bigEndian: false)
        application.put(mainTitleID ?? titleID, at: 0x118, count: 8, bigEndian: false)
        application[0x18D] = 2
        application[0x18F] = 4
        application.put(1, at: 0x1A0, count: 4, bigEndian: false)
        application.put(2, at: 0x1A4, count: 4, bigEndian: false)
        application.replaceSubrange(0x200..<0x205, with: ".code".utf8)
        application.put(1, at: 0x20C, count: 4, bigEndian: false)
        self.main = application
        var optional = Data(application.prefix(0x600))
        optional.put(3, at: 0x104, count: 4, bigEndian: false)
        optional.put(auxiliaryTitleID ?? titleID, at: 0x118, count: 8, bigEndian: false)
        optional[0x18D] = 9
        optional[0x400] = 42
        let contents = includesAuxiliary ? [application, optional] : [application]
        let auxiliaryIndex: UInt64 = category == 0x0004000E ? 4 : 1

        var ticket = Data(repeating: 0, count: 0x2C0)
        ticket.put(0x10004, at: 0, count: 4)
        ticket.put(titleID, at: 0x140 + 0x9C, count: 8)
        let body = 0x140
        let chunks = body + 0x9C4
        var tmd = Data(repeating: 0, count: chunks + contents.count * 0x30)
        tmd.put(0x10004, at: 0, count: 4)
        tmd.put(titleID, at: body + 0x4C, count: 8)
        tmd.put(42, at: body + 0x9C, count: 2)
        tmd.put(UInt64(contents.count), at: body + 0x9E, count: 2)
        for (ordinal, content) in contents.enumerated() {
            let row = chunks + ordinal * 0x30
            tmd.put(UInt64(ordinal + 1) * 0x1000, at: row, count: 4)
            tmd.put(ordinal == 0 ? 0 : auxiliaryIndex, at: row + 4, count: 2)
            tmd.put(ordinal == 0 ? mainFlags : 0x4000, at: row + 6, count: 2)
            tmd.put(UInt64(content.count), at: row + 8, count: 8)
            tmd.replaceSubrange((row + 16)..<(row + 48), with: Array(SHA256.hash(data: content)))
        }
        tmd.put(UInt64(contents.count), at: body + 0xC6, count: 2)
        let chunksHash = Array(SHA256.hash(data: tmd[chunks...]))
        tmd.replaceSubrange((body + 0xC8)..<(body + 0xE8), with: chunksHash)
        let infoHash = Array(SHA256.hash(data: tmd[(body + 0xC4)..<chunks]))
        tmd.replaceSubrange((body + 0xA4)..<(body + 0xC4), with: infoHash)
        let ticketOffset = 0x2040
        metadataOffset = (ticketOffset + ticket.count + 0x3F) & ~0x3F
        contentOffset = (metadataOffset + tmd.count + 0x3F) & ~0x3F
        var file = Data(repeating: 0, count: contentOffset)
        file.put(0x2020, at: 0, count: 4, bigEndian: false)
        file.put(UInt64(ticket.count), at: 12, count: 4, bigEndian: false)
        file.put(UInt64(tmd.count), at: 16, count: 4, bigEndian: false)
        file.put(UInt64(contents.reduce(0) { $0 + $1.count }), at: 24, count: 8, bigEndian: false)
        file[0x20] = 0x80
        if includesAuxiliary { file[0x20] |= 0x80 >> auxiliaryIndex }
        file.replaceSubrange(ticketOffset..<(ticketOffset + ticket.count), with: ticket)
        file.replaceSubrange(metadataOffset..<(metadataOffset + tmd.count), with: tmd)
        contents.forEach { file.append($0) }
        bytes = file
    }
}

private extension Data {
    mutating func put(_ value: UInt64, at index: Int, count: Int, bigEndian: Bool = true) {
        for byte in 0..<count {
            let shift = bigEndian ? (count - 1 - byte) * 8 : byte * 8
            self[index + byte] = UInt8(truncatingIfNeeded: value >> shift)
        }
    }
}

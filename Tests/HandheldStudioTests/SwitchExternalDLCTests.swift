import Foundation
import Testing
@testable import HandheldStudio
@testable import ROMCatalog

@Test
func switchDLCErrorsKeepTheirOriginalDiagnosticsAtTheAppBoundary() {
    let messages: [(Error, String)] = [
        (SwitchDLCArchive.Issue.missingHeaderKey, "请先在所选模拟器的系统资料中配置可读取的 NCA 头部密钥。"),
        (SwitchDLCArchive.Issue.unreadableHeader, "无法读取包内的 NCA 头部。请检查文件和所选模拟器的系统资料。"),
        (SwitchDLCArchive.Issue.noMatchingContent, "此包没有与这个本体 Title ID 匹配的 DLC。"),
        (SwitchDLCArchive.Issue.mixedContent, "请选择单独的 DLC 包。这个文件还包含其他游戏内容。"),
        (SwitchDLCArchive.ExternalDLCIssue.sourceChanged, "读取期间 Switch 附加内容包发生变化。请重新启动游戏。"),
        (SwitchDLCArchive.ExternalDLCIssue.destinationExists, "Switch 附加内容临时文件已存在。请重新启动游戏。"),
        (SwitchDLCArchive.ExternalDLCIssue.exceedsLimit, "Switch 附加内容超出可用存储空间或文件大小限制。")
    ]
    for (error, message) in messages {
        #expect(!(error is LocalizedError))
        #expect(RuntimeAlerts.message(for: error) == message)
    }
}

@Test(arguments: [false, true])
func switchPrepareExternalDLCExtractsOnlyCompleteAddOnsAndTheirTickets(card: Bool) throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let title: UInt64 = 0x0100000012AB2000
    let rightsID = Data(1...16)
    let matchingData = externalDLCHeader(
        "e6ad712dbc7c352c6fb58bcdfde77e28d8461b8a20111f60daa83e1f43ec06a8da661d3dd69fadfc33e4016ec8916bd39aeb28a08e9b24e21ff7b0dd5c099548")
        + Data(repeating: 0xA0, count: 1_048_576)
    let missingMeta = externalDLCHeader(
        "e6ad712dbc7c352c6fb58bcdfde77e28a4958a775fc4c9d1002e744c4dff517dda661d3dd69fadfc33e4016ec8916bd306fa8f988f748563754b19e5b76954bf")
    let missingData = externalDLCHeader(
        "c49ab3eda9a38044c30b6a29b20e7699ac810852eeaa6d7a4bb0307423ffcc77da661d3dd69fadfc33e4016ec8916bd3b5cd1488c9461e3a6bed3b87d4ba6a36")
    let meta = SwitchIdentificationFixture.Header.addOnMeta.data
    let rsaTicket = externalDLCTicket(signature: 0x10004, rightsID: rightsID, offset: 0x2A0)
    let ecdsaTicket = externalDLCTicket(signature: 0x10005, rightsID: rightsID, offset: 0x1E0)
    let unrelatedTicket = externalDLCTicket(signature: 0x10003, rightsID: Data(0x21...0x30), offset: 0x3A0)
    let secure: [(String, Data)] = [
        ("update.cnmt.nca", SwitchIdentificationFixture.Header.updateMeta.data),
        ("base.nca", SwitchIdentificationFixture.Header.baseProgram.data),
        ("control.nca", SwitchIdentificationFixture.Header.updateControl.data),
        ("keep.cnmt.nca", meta), ("unpaired.cnmt.nca", missingData),
        ("keep.nca", matchingData), ("unpaired.nca", missingMeta),
        ("correct.tik", rsaTicket), ("other-valid.tik", ecdsaTicket),
        ("wrong.tik", unrelatedTicket), ("unused.cert", rsaTicket),
    ]
    let original = fixture.folder.appending(path: card ? "Mixed.XCI" : "Mixed.NSP")
    let originalBytes = card ? externalDLCCard(secure: secure, normal: [("only-in-normal.tik", rsaTicket)])
        : SwitchIdentificationFixture.package(secure)
    try originalBytes.write(to: original)
    let output = fixture.folder.appending(path: "DLC.nsp")

    #expect(try SwitchDLCArchive.prepareExternalDLC(original, keys: fixture.keys, titleID: title,
                                                   extractingTo: output) == .extracted)
    #expect(try Data(contentsOf: original) == originalBytes)
    let file = try FileHandle(forReadingFrom: output)
    defer { try? file.close() }
    let length = try file.seekToEnd()
    let table = try SwitchContainerInspection.table(in: file, from: 0, through: length, format: .pfs)
    #expect(table.entries.map(\.name) == ["keep.cnmt.nca", "keep.nca", "correct.tik", "other-valid.tik"])
    let members = try table.entries.map { entry in
        try SwitchContainerInspection.read(file, at: entry.range.lowerBound,
                                            length: entry.range.upperBound - entry.range.lowerBound, end: length)
    }
    #expect(members == [meta, matchingData, rsaTicket, ecdsaTicket])
    let outputBefore = try Data(contentsOf: output)
    #expect(throws: SwitchDLCArchive.ExternalDLCIssue.destinationExists) {
        try SwitchDLCArchive.prepareExternalDLC(original, keys: fixture.keys, titleID: title, extractingTo: output)
    }
    #expect(try Data(contentsOf: output) == outputBefore)
}

@Test
func switchPrepareExternalDLCLeavesStandaloneAndIncompletePackagesUncopied() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let title: UInt64 = 0x0100000012AB2000
    let output = fixture.folder.appending(path: "Unused.nsp")
    let standalone = try fixture.package([.addOnData])
    #expect(try SwitchDLCArchive.prepareExternalDLC(standalone, keys: fixture.keys, titleID: title,
                                                  extractingTo: output) == .standalone)
    let mixedWithoutMeta = try fixture.package([.updateMeta, .addOnData])
    #expect(try SwitchDLCArchive.prepareExternalDLC(mixedWithoutMeta, keys: fixture.keys, titleID: title,
                                                  extractingTo: output) == .none)
    #expect(try SwitchDLCArchive.prepareExternalDLC(standalone, keys: fixture.keys, titleID: title + 0x2000,
                                                  extractingTo: output) == .none)
    let noKeys = fixture.folder.appending(path: "missing.keys")
    #expect(throws: SwitchDLCArchive.Issue.missingHeaderKey) {
        try SwitchDLCArchive.prepareExternalDLC(standalone, keys: noKeys, titleID: title, extractingTo: output)
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
}

/// The first four XTS blocks were produced independently with OpenSSL AES ECB and a zero test key.
private func externalDLCHeader(_ encryptedFields: String) -> Data {
    let bytes = stride(from: 0, to: encryptedFields.count, by: 2).map { offset in
        UInt8(encryptedFields.dropFirst(offset).prefix(2), radix: 16)!
    }
    var archive = Data(repeating: 0, count: 0xC00)
    archive.replaceSubrange(0x200..<(0x200 + bytes.count), with: bytes)
    return archive
}

private func externalDLCTicket(signature: UInt64, rightsID: Data, offset: Int) -> Data {
    var ticket = Data(repeating: 0, count: 0x500)
    ticket.replaceSubrange(0..<4, with: SwitchIdentificationFixture.littleEndian(signature, count: 4))
    ticket.replaceSubrange(offset..<(offset + rightsID.count), with: rightsID)
    return ticket
}

private func externalDLCCard(secure: [(String, Data)], normal: [(String, Data)]) -> Data {
    let securePartition = SwitchIdentificationFixture.package(secure, hashed: true)
    let normalPartition = SwitchIdentificationFixture.package(normal, hashed: true)
    let root = SwitchIdentificationFixture.package([("normal", normalPartition), ("secure", securePartition)], hashed: true)
    let rootHeaderSize = root.count - normalPartition.count - securePartition.count
    var header = Data(repeating: 0, count: 0x200)
    header.replaceSubrange(0x100..<0x104, with: "HEAD".utf8)
    header.replaceSubrange(0x130..<0x138, with: SwitchIdentificationFixture.littleEndian(0x200, count: 8))
    header.replaceSubrange(0x138..<0x140, with: SwitchIdentificationFixture.littleEndian(UInt64(rootHeaderSize), count: 8))
    return header + root
}

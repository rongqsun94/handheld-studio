import CommonCrypto
import CryptoKit
import Foundation
import Testing
@testable import ROMCatalog

@Test
func switchNCZRestoresLongSolidStreamAfterThePreservedHeader() throws {
    let phrase = Data("macOS NCZ streamed content block details:\n".utf8) + Data(0..<64)
    let plaintext = (0..<10_000).reduce(into: Data()) { result, _ in result += phrase }
    // zstd -13 emitted one solid frame containing multiple entropy-compressed blocks.
    let packed = try #require(Data(base64Encoded:
        "KLUv/QRgpAMApAZtYWNPUyBOQ1ogc3RyZWFtZWQgY29udGVudCBibG9jayBkZXRhaWxzOgoAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/AQDq5H+bhyhMAAAIDgEA/P85EAJMAAAITgEA/P85EAJMAAAIFAEA/P85EAJMAAAIcgEA/P85EAJMAAAIGgEA/P85EAJMAAAIIAEA/P85EAJMAAAIIAEA/P85EAJFAAAIbgEAnIwHQmJXHPk="
    ))
    let header = Data(repeating: 0x72, count: 0x4000)
    let sections = nczSection(offset: 0xc00, size: UInt64(plaintext.count + 0x3400), type: 1)
    let archive = header + nczHeader(1) + sections + packed
    try withNCZInput(archive) { input, range, output, url in
        let member = try SwitchNCZ(file: input, range: range)
        let digest = try member.write(from: input, to: output)
        #expect(member.size == header.count + plaintext.count)
        #expect(digest == SHA256.hash(data: header + plaintext))
        #expect(try Data(contentsOf: url) == header + plaintext)
    }
    try withNCZInput(archive + [0], outputPrefix: Data()) { input, range, output, _ in
        let member = try SwitchNCZ(file: input, range: range)
        #expect(throws: SwitchNCZ.Issue.invalidStream) { try member.write(from: input, to: output) }
    }
}

@Test
func switchNCZRestoresStoredAndCompressedBlocksAcrossCTRSections() throws {
    let blockSize = 0x4000
    let remainder = 1_105
    let header = Data((0..<blockSize).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 6)) })
    let stored = Data((0..<blockSize).map { UInt8(truncatingIfNeeded: 7 * $0 + 31) })
    let tail = Data(repeating: 0x41, count: remainder)
    let keyA = Data(0..<16)
    let keyB = Data(16..<32)
    let nonceA = Data(32..<40)
    let nonceB = Data(40..<48)
    let firstOffset = 0x4100
    // The section end is inside the second block and the second counter starts mid-block.
    let secondOffset = 0x8013
    let end = blockSize * 2 + remainder
    let sections = nczSection(offset: UInt64(firstOffset), size: UInt64(secondOffset - firstOffset),
                              type: 3, key: keyA, nonce: nonceA)
        + nczSection(offset: UInt64(secondOffset), size: UInt64(end - secondOffset),
                     type: 4, key: keyB, nonce: nonceB)
    let compressedBlock = nczRLEFrame(byte: 0x41, count: remainder)
    let blockHeader = Data("NCZBLOCK".utf8) + Data([2, 1, 0, 14]) + nczLittle(2, bytes: 4)
        + nczLittle(UInt64(blockSize + remainder), bytes: 8) + nczLittle(UInt64(blockSize), bytes: 4)
        + nczLittle(UInt64(compressedBlock.count), bytes: 4)
    let archive = header + nczHeader(2) + sections + blockHeader + stored + compressedBlock
    let plaintext = stored + tail
    let firstPlain = Data(plaintext[(firstOffset - blockSize)..<(secondOffset - blockSize)])
    let secondPlain = Data(plaintext[(secondOffset - blockSize)...])
    let encryptedA = try encryptTestNCZ(firstPlain, key: keyA, nonce: nonceA, offset: firstOffset)
    let encryptedB = try encryptTestNCZ(secondPlain, key: keyB, nonce: nonceB, offset: secondOffset)
    let expected = header + plaintext.prefix(firstOffset - blockSize) + encryptedA + encryptedB

    let prefix = Data([0xca, 0x11])
    try withNCZInput(archive, outputPrefix: prefix) { input, range, output, url in
        let member = try SwitchNCZ(file: input, range: range)
        #expect(member.size == end)
        #expect(try member.write(from: input, to: output) == SHA256.hash(data: expected))
        #expect(try Data(contentsOf: url) == prefix + expected)
    }
    var broken = archive
    broken[0x4000 + 16 + 128 + 28] = 0xff
    broken[0x4000 + 16 + 128 + 29] = 0xff
    try withNCZInput(broken) { input, range, _, _ in
        #expect(throws: SwitchNCZ.Issue.invalidBlocks) { try SwitchNCZ(file: input, range: range) }
    }
}

private func withNCZInput(_ archive: Data, outputPrefix: Data = Data(),
                          _ test: (FileHandle, Range<UInt64>, FileHandle, URL) throws -> Void) throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "ncz-test-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: folder) }
    let inputURL = folder.appending(path: "input.ncz")
    let outputURL = folder.appending(path: "output.nca")
    let preamble = Data(repeating: 0xff, count: 13)
    try (preamble + archive + [0, 0, 0]).write(to: inputURL)
    try outputPrefix.write(to: outputURL)
    let input = try FileHandle(forReadingFrom: inputURL)
    let output = try FileHandle(forWritingTo: outputURL)
    defer { try? input.close(); try? output.close() }
    try output.seek(toOffset: UInt64(outputPrefix.count))
    try test(input, UInt64(preamble.count)..<UInt64(preamble.count + archive.count), output, outputURL)
}

private func nczHeader(_ count: UInt64) -> Data {
    Data("NCZSECTN".utf8) + nczLittle(count, bytes: 8)
}

private func nczSection(offset: UInt64, size: UInt64, type: UInt64,
                        key: Data = Data(repeating: 0, count: 16),
                        nonce: Data = Data(repeating: 0, count: 8)) -> Data {
    nczLittle(offset, bytes: 8) + nczLittle(size, bytes: 8) + nczLittle(type, bytes: 8)
        + Data(repeating: 0, count: 8) + key + nonce + Data(repeating: 0, count: 8)
}

private func nczRLEFrame(byte: UInt8, count: Int) -> Data {
    Data([0x28, 0xb5, 0x2f, 0xfd, 0xa0]) + nczLittle(UInt64(count), bytes: 4)
        + nczLittle(UInt64(count << 3 | 3), bytes: 3) + [byte]
}

private func nczLittle(_ value: UInt64, bytes: Int) -> Data {
    Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
}

private func encryptTestNCZ(_ plaintext: Data, key: Data, nonce: Data, offset: Int) throws -> Data {
    // Independently derive CTR from ECB-encrypted counters for the synthetic test keys.
    let firstBlock = offset / 16
    let blockCount = (offset % 16 + plaintext.count + 15) / 16
    var counters = Data()
    for index in firstBlock..<(firstBlock + blockCount) {
        var counter = UInt64(index).bigEndian
        counters += nonce
        withUnsafeBytes(of: &counter) { counters.append(contentsOf: $0) }
    }
    var encrypted = Data(count: counters.count)
    var written = 0
    let status = counters.withUnsafeBytes { input in
        key.withUnsafeBytes { keyBytes in
            encrypted.withUnsafeMutableBytes { output in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                        keyBytes.baseAddress, keyBytes.count, nil, input.baseAddress, input.count,
                        output.baseAddress, output.count, &written)
            }
        }
    }
    try #require(status == kCCSuccess && written == counters.count)
    return Data(zip(plaintext, encrypted.dropFirst(offset % 16)).map { $0 ^ $1 })
}

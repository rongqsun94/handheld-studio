import Foundation
import Testing
@testable import HandheldStudio

@Test
func cartridgePatchChecksumRecognizesAllPublishedHexForms() throws {
    let values = [
        (" CBF43926\n", CartridgePatchChecksum.Algorithm.crc32),
        ("0xCBF43926", .crc32),
        ("25f9e794323b453885f5181f1b624d0b", .md5),
        ("f7c3bc1d808e04732adf679965ccc34ca7ae3441", .sha1),
        ("15e2b0d3c33891ebb0f1ef609ec419420c20e320ce94c65fbc8c3312448eb225", .sha256)
    ]
    for (text, algorithm) in values {
        let parsed = try CartridgePatchChecksum.parse(text)
        #expect(parsed?.algorithm == algorithm)
        #expect(parsed?.value.utf8.count == algorithm.digits)
    }
    #expect(try CartridgePatchChecksum.parse("  \n") == nil)
    #expect(throws: CartridgePatchChecksum.Issue.invalidHex) { try CartridgePatchChecksum.parse("CBF4392X") }
    #expect(throws: CartridgePatchChecksum.Issue.invalidHex) {
        try CartridgePatchChecksum.parse("0x" + String(repeating: "F", count: 64))
    }
}

@Test
func cartridgePatchChecksumVerifiesTheSameDataAcrossReadChunks() throws {
    let input = Data("123456789".utf8)
    let expected = [
        "CBF43926", "25F9E794323B453885F5181F1B624D0B", "F7C3BC1D808E04732ADF679965CCC34CA7AE3441",
        "15E2B0D3C33891EBB0F1EF609EC419420C20E320CE94C65FBC8C3312448EB225"
    ]
    for value in expected {
        let parsed = try CartridgePatchChecksum.parse(value)
        let checksum = try #require(parsed)
        let actual = try checksum.algorithm.digest {
            try $0(Data(input.prefix(4)))
            try $0(Data(input.dropFirst(4)))
        }
        #expect(actual == value)
        try checksum.verify(sha256: expected[3]) { try $0(input) }
    }
}

@Test
func cartridgePatchAlertsLocalizeFailuresAndPreserveChecksumDetails() {
    let actual = "fixture 100% %@"
    let messages: [(any Error, String)] = [
        (CartridgePatch.Failure.incorrectFormat, "补丁内容与文件扩展名不符。"),
        (CartridgePatch.Failure.malformed, "补丁内容不完整或包含无效的读写位置。"),
        (CartridgePatch.Failure.invalidPatchChecksum, "补丁文件的校验值不符。"),
        (CartridgePatch.Failure.incorrectSource, "当前游戏文件与补丁要求的原始版本不符。"),
        (CartridgePatch.Failure.invalidTargetChecksum, "应用补丁后的校验值不符。"),
        (CartridgePatch.Failure.outputTooLarge, "应用补丁后的游戏文件超过此平台支持的大小。"),
        (CartridgePatchChecksum.Issue.invalidHex, "请输入十六进制的 CRC32、MD5、SHA-1 或 SHA-256 校验值。"),
        (CartridgePatchChecksum.Issue.mismatch(algorithm: .sha1, actual: actual),
         "原版文件的 SHA-1 与指定值不符。\n读到的校验值为 \(actual)。"),
    ]
    for (issue, expected) in messages {
        #expect(RuntimeAlerts.message(for: issue) == expected)
    }
}

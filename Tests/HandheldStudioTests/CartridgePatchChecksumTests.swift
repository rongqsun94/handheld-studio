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
    #expect(throws: StudioError.self) { try CartridgePatchChecksum.parse("CBF4392X") }
    #expect(throws: StudioError.self) { try CartridgePatchChecksum.parse("0x" + String(repeating: "F", count: 64)) }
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

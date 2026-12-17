import Foundation
import Testing
@testable import HandheldStudio

struct IPS32PatchTests {
    @Test
    func ips32AppliesLiteralsAndRunsBeyondTheIPSAddressLimit() throws {
        let source = Data([0x20, 0x40])
        let highOffset = 0x01000001
        let finalSize = highOffset + 5
        let patch = Data("IPS32".utf8) + bytes("01 00 00 01 00 02 cc 12 01 00 00 03 00 00 00 03 7d")
            + Data("EEOF".utf8)

        let result = try CartridgePatch.apply(patch, format: .ips32, to: source, maximumOutputSize: finalSize)
        #expect(result.count == finalSize)
        #expect(result.prefix(source.count) == source)
        #expect(result[source.count] == 0)
        #expect(result[highOffset - 1] == 0)
        #expect(result.suffix(5) == bytes("cc 12 7d 7d 7d"))
        #expect(throws: CartridgePatch.Failure.outputTooLarge) {
            try CartridgePatch.apply(patch, format: .ips32, to: source, maximumOutputSize: finalSize - 1)
        }
    }

    @Test
    func ips32FourByteTrailerCanTruncateRecordsOrExtendTheSource() throws {
        let source = Data("abcdef".utf8)
        let patch = Data("IPS32".utf8) + bytes("00 00 00 02 00 02 58 59 ff ff ff fe 00 02 34 35")
            + Data("EEOF".utf8)
        #expect(try CartridgePatch.apply(patch + bytes("00 00 00 03"), format: .ips32, to: source,
                                         maximumOutputSize: 3) == Data("abX".utf8))
        #expect(throws: CartridgePatch.Failure.outputTooLarge) {
            try CartridgePatch.apply(patch, format: .ips32, to: source, maximumOutputSize: 12)
        }
        let empty = Data("IPS32EEOF".utf8)
        #expect(try CartridgePatch.apply(empty + bytes("00 00 00 08"), format: .ips32, to: source,
                                         maximumOutputSize: 8) == source + Data([0, 0]))
        #expect(try CartridgePatch.apply(empty + bytes("00 00 00 00"), format: .ips32, to: source,
                                         maximumOutputSize: 0).isEmpty)
    }

    @Test
    func ips32DistinguishesBothMagicValuesAndRejectsMalformedRecords() throws {
        let source = Data([0x31])
        let header = Data("IPS32".utf8)
        let footer = Data("EEOF".utf8)
        let malformed = [
            header + Data("EOF".utf8),
            header + footer + bytes("00 00 04"),
            header + bytes("00 00 00 01 00 00 00 00 bb") + footer,
            header + bytes("00 00 00 01 00 02 cc")
        ]
        for patch in malformed {
            #expect(throws: CartridgePatch.Failure.malformed) {
                try CartridgePatch.apply(patch, format: .ips32, to: source, maximumOutputSize: 16)
            }
        }
        #expect(throws: CartridgePatch.Failure.incorrectFormat) {
            try CartridgePatch.apply(header + footer, format: .ips, to: source, maximumOutputSize: 16)
        }
        let classicTerminatorOffset = 0x454f46
        let literal = header + bytes("00 45 4f 46 00 01 a1") + footer
        let result = try CartridgePatch.apply(literal, format: .ips32, to: source,
                                              maximumOutputSize: classicTerminatorOffset + 1)
        #expect(result[classicTerminatorOffset] == 0xa1)
    }

    @Test
    func crc32ContinuesFromAFinalizedSeed() throws {
        let first = Data("1234".utf8)
        let second = Data("56789".utf8)
        let seed = try first.withUnsafeBytes { try CartridgePatch.crc32($0, count: $0.count) }
        let streamed = try second.withUnsafeBytes { try CartridgePatch.crc32($0, count: $0.count, seed: seed) }
        #expect(streamed == 0xcbf43926)
    }

    private func bytes(_ hex: String) -> Data {
        Data(hex.split(separator: " ").map { UInt8($0, radix: 16)! })
    }
}

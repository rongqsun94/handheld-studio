import Foundation
import Testing
@testable import HandheldStudio

struct CartridgePatchTests {
    @Test
    func ipsWritesLiteralsAndRunsWithZeroFillAndOptionalFinalSize() throws {
        let source = Data("ABCDEFGH".utf8)
        let patch = Data("PATCH".utf8) + bytes("00 00 01 00 02 58 59 00 00 0a 00 00 00 03 52") + Data("EOF".utf8)
        let output = Data("AXYDEFGH".utf8) + bytes("00 00 52 52 52")

        #expect(try CartridgePatch.apply(patch, format: .ips, to: source, maximumOutputSize: 13) == output)
        #expect(try CartridgePatch.apply(patch + bytes("00 00 0c"), format: .ips, to: source,
                                         maximumOutputSize: 12) == output.prefix(12))
        #expect(try CartridgePatch.apply(patch + bytes("00 00 0e"), format: .ips, to: source,
                                         maximumOutputSize: 14) == output + bytes("00"))
        #expect(throws: CartridgePatch.Failure.outputTooLarge) {
            try CartridgePatch.apply(patch, format: .ips, to: source, maximumOutputSize: 12)
        }
    }

    @Test
    func ipsRejectsAnIncompleteRecordOrUnexpectedFooterData() {
        let source = Data("abcdefgh".utf8)
        let incomplete = Data("PATCH".utf8) + bytes("00 00 01 00 02 58")
        let badLength = Data("PATCHEOF".utf8) + bytes("00")
        let emptyRun = Data("PATCH".utf8) + bytes("00 00 01 00 00 00 00 41") + Data("EOF".utf8)
        for patch in [incomplete, badLength, emptyRun] {
            #expect(throws: CartridgePatch.Failure.malformed) {
                try CartridgePatch.apply(patch, format: .ips, to: source, maximumOutputSize: 32)
            }
        }
        #expect(throws: CartridgePatch.Failure.incorrectFormat) {
            try CartridgePatch.apply(incomplete, format: .ups, to: source, maximumOutputSize: 32)
        }
    }

    @Test
    func upsAppliesGrowthAndShrinkAndConsumesUnchangedTerminators() throws {
        let source = bytes("10 20 30 40 50")
        let growth = bytes("55 50 53 31 85 87 81 b9 00 80 01 00 81 b0 00 c0 34 89 b9 d9 1e 8f e5 1a cf a3 36")
        let shrink = bytes("55 50 53 31 85 82 80 01 00 80 30 40 50 00 c0 34 89 b9 27 11 6e 29 63 f4 b8 26")
        #expect(try CartridgePatch.apply(growth, format: .ups, to: source, maximumOutputSize: 7) == bytes("10 99 30 41 50 00 b0"))
        #expect(try CartridgePatch.apply(shrink, format: .ups, to: source, maximumOutputSize: 2) == bytes("11 20"))

        let sameLength = bytes("55 50 53 31 02 80 02 80 01 80 01 00 36 5d d9 d6 a0 6d de a1 fb 0f 58 65")
        let longerSource = Data(repeating: 0x44, count: 130)
        #expect(try CartridgePatch.apply(sameLength, format: .ups, to: longerSource, maximumOutputSize: 130)
            == longerSource.dropLast() + bytes("45"))
    }

    @Test
    func upsRejectsXORDataOutsideTheFilesOrWithoutATerminator() {
        let source = bytes("10 20 30 40 50")
        let outOfRange = bytes("55 50 53 31 85 85 85 01 00 c0 34 89 b9 c0 34 89 b9 21 1c 56 b5")
        let withoutTerminator = bytes("55 50 53 31 85 85 80 01 c0 34 89 b9 c0 34 89 b9 f5 9e 3a 51")
        for patch in [outOfRange, withoutTerminator] {
            #expect(throws: CartridgePatch.Failure.malformed) {
                try CartridgePatch.apply(patch, format: .ups, to: source, maximumOutputSize: 32)
            }
        }
    }

    @Test
    func bpsHandlesAllFourCommandsIncludingBackwardsAndOverlappingCopies() throws {
        let source = Data("0ABCDE".utf8).dropFirst()
        let patch = Data([0]) + bpsExample
        let result = try CartridgePatch.apply(patch.dropFirst(), format: .bps, to: source, maximumOutputSize: 15)
        #expect(result == Data("ABxyDEBCBCBCBAB".utf8))
    }

    @Test
    func bpsRejectsWrongSourceAndBothInvalidChecksums() {
        let source = Data("ABCDE".utf8)
        #expect(throws: CartridgePatch.Failure.incorrectSource) {
            try CartridgePatch.apply(bpsExample, format: .bps, to: Data("EDCBA".utf8), maximumOutputSize: 15)
        }
        let corruptPatch = bpsExample.dropLast() + bytes("42")
        #expect(throws: CartridgePatch.Failure.invalidPatchChecksum) {
            try CartridgePatch.apply(corruptPatch, format: .bps, to: source, maximumOutputSize: 15)
        }
        let wrongTarget = bytes("42 50 53 31 85 8f 81 7a 84 85 78 79 86 86 86 89 93 8c 87 97 d5 1a d3 72 9b 2b 00 e7 e2 e3 46 f9")
        #expect(throws: CartridgePatch.Failure.invalidTargetChecksum) {
            try CartridgePatch.apply(wrongTarget, format: .bps, to: source, maximumOutputSize: 15)
        }
        #expect(throws: CartridgePatch.Failure.outputTooLarge) {
            try CartridgePatch.apply(bpsExample, format: .bps, to: source, maximumOutputSize: 14)
        }
    }

    @Test
    func bpsRejectsUnwrittenTargetReferencesAndIntegerOverflow() {
        let source = Data("ABCDE".utf8)
        let readsUnwrittenTarget = bytes("42 50 53 31 85 81 80 83 80 d5 1a d3 72 0b cf 0e 1b f2 01 af b8")
        let overflowingNumber = bytes("42 50 53 31 85 81 7f 7f 7f 7f 7f 7f 7f 7f 7f 7f 81 d5 1a d3 72 8b 9e d9 d3 a5 99 09 bf")
        for patch in [readsUnwrittenTarget, overflowingNumber] {
            #expect(throws: CartridgePatch.Failure.malformed) {
                try CartridgePatch.apply(patch, format: .bps, to: source, maximumOutputSize: 32)
            }
        }
    }

    // Fixture checksums were calculated with Python's standard zlib.crc32.
    private var bpsExample: Data {
        bytes("42 50 53 31 85 8f 81 7a 84 85 78 79 86 86 86 89 93 8c 87 97 d5 1a d3 72 9a 2b 00 e7 87 84 fa 41")
    }

    private func bytes(_ hex: String) -> Data {
        Data(hex.split(separator: " ").map { UInt8($0, radix: 16)! })
    }
}

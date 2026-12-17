import CommonCrypto
import CryptoKit
import Foundation
import ZstdDecoder

/// A compressed Nintendo Content Archive inside an NSZ or XCZ container.
/// The preserved NCA header and stored section counters reconstruct the original encrypted bytes.
struct SwitchNCZ {
    enum Issue: LocalizedError, Equatable {
        case invalidHeader, invalidSections, unsupportedEncryption, invalidBlocks, invalidStream, truncated

        var errorDescription: String? {
            switch self {
            case .invalidHeader: "Switch 压缩备份中的 NCZ 文件头无效。"
            case .invalidSections: "NCZ 的数据区间重叠、缺失或超出范围。"
            case .unsupportedEncryption: "NCZ 使用当前版本无法还原的加密类型。"
            case .invalidBlocks: "NCZ 的压缩分块表无效。"
            case .invalidStream: "NCZ 的压缩数据损坏或展开尺寸不符。"
            case .truncated: "NCZ 的数据未完整写入。"
            }
        }
    }

    private static let ncaHeaderSize: UInt64 = 0x4000
    private static let chunkSize = 256 * 1024
    private static let zstdMagic: [UInt8] = [0x28, 0xb5, 0x2f, 0xfd]

    private enum Encryption {
        case none
        case ctr(key: Data, nonce: Data)
    }

    private struct Section {
        let range: Range<UInt64>
        let encryption: Encryption
    }

    private enum Payload {
        case solid(Range<UInt64>)
        case blocks(offset: UInt64, size: UInt64, lengths: [UInt32])
    }

    let size: UInt64
    private let headerOffset: UInt64
    private let sections: [Section]
    private let payload: Payload

    init(file: FileHandle, range: Range<UInt64>) throws {
        let headerOffset = range.lowerBound
        let prefixSize = Self.ncaHeaderSize + 16
        guard range.upperBound - headerOffset >= prefixSize else { throw Issue.truncated }
        let header = try Self.read(file, at: headerOffset + Self.ncaHeaderSize, count: 16, end: range.upperBound)
        guard header.prefix(8).elementsEqual("NCZSECTN".utf8) else { throw Issue.invalidHeader }
        let sectionCount = Self.little(header[8..<16])
        guard (1...65_536).contains(sectionCount) else { throw Issue.invalidSections }
        let tableOffset = headerOffset + prefixSize
        let tableSize = sectionCount * 64
        let table = try Self.read(file, at: tableOffset, count: Int(tableSize), end: range.upperBound)
        let sections = try Self.parseSections(table)
        guard let size = sections.last?.range.upperBound, size > Self.ncaHeaderSize else { throw Issue.invalidSections }
        let payloadOffset = tableOffset + tableSize
        let remaining = payloadOffset..<range.upperBound
        let marker = try Self.read(file, at: payloadOffset, count: Int(min(8, range.upperBound - payloadOffset)),
                                   end: range.upperBound)
        if marker.elementsEqual("NCZBLOCK".utf8) {
            payload = try Self.parseBlocks(file, range: remaining, expectedSize: size - Self.ncaHeaderSize)
        } else {
            guard marker.prefix(4).elementsEqual(Self.zstdMagic) else { throw Issue.invalidStream }
            payload = .solid(remaining)
        }
        self.size = size
        self.headerOffset = headerOffset
        self.sections = sections
    }

    /// Writes an NCA at the output's current offset and reports the reconstructed content digest.
    func write(from input: FileHandle, to output: FileHandle) throws -> SHA256.Digest {
        let header = try Self.read(input, at: headerOffset, count: Int(Self.ncaHeaderSize),
                                   end: headerOffset + Self.ncaHeaderSize)
        var writer = Writer(sections: sections, output: output)
        try output.write(contentsOf: header)
        writer.hash.update(data: header)
        guard let stream = hs_zstd_create_stream() else { throw Issue.invalidStream }
        defer { hs_zstd_free_stream(stream) }

        switch payload {
        case .solid(let range):
            try Self.decode(input, range: range, expected: size - Self.ncaHeaderSize,
                            stream: stream, writer: &writer)
        case .blocks(let offset, let blockSize, let lengths):
            var sourceOffset = offset
            for length in lengths {
                let expected = min(blockSize, size - writer.position)
                let end = sourceOffset + UInt64(length)
                if UInt64(length) == expected {
                    while sourceOffset < end {
                        try Task.checkCancellation()
                        let count = Int(min(UInt64(Self.chunkSize), end - sourceOffset))
                        let bytes = try Self.read(input, at: sourceOffset, count: count, end: end)
                        try bytes.withUnsafeBytes { try writer.append($0) }
                        sourceOffset += UInt64(count)
                    }
                } else {
                    try Self.decode(input, range: sourceOffset..<end, expected: expected,
                                    stream: stream, writer: &writer)
                    sourceOffset = end
                }
            }
        }
        guard writer.position == size else { throw Issue.invalidStream }
        return writer.hash.finalize()
    }

    private static func parseSections(_ bytes: Data) throws -> [Section] {
        var result: [Section] = []
        var previousEnd: UInt64?
        for current in stride(from: 0, to: bytes.count, by: 64) {
            let offset = little(bytes[current..<(current + 8)])
            let length = little(bytes[(current + 8)..<(current + 16)])
            let (end, overflow) = offset.addingReportingOverflow(length)
            guard !overflow, length > 0, end <= UInt64(Int64.max),
                  previousEnd.map({ $0 == offset }) ?? true else { throw Issue.invalidSections }
            if previousEnd == nil, offset > ncaHeaderSize {
                // The initial alignment gap is part of the compressed stream and has no CTR layer.
                result.append(Section(range: ncaHeaderSize..<offset, encryption: .none))
            }
            previousEnd = end
            guard end > ncaHeaderSize else { continue }
            let type = little(bytes[(current + 16)..<(current + 24)])
            let encryption: Encryption
            switch type {
            case 0, 1:
                encryption = .none
            case 3, 4:
                encryption = .ctr(key: Data(bytes[(current + 32)..<(current + 48)]),
                                  nonce: Data(bytes[(current + 48)..<(current + 56)]))
            default:
                throw Issue.unsupportedEncryption
            }
            result.append(Section(range: max(offset, ncaHeaderSize)..<end, encryption: encryption))
        }
        return result
    }

    private static func parseBlocks(_ file: FileHandle, range: Range<UInt64>, expectedSize: UInt64) throws -> Payload {
        let header = try read(file, at: range.lowerBound, count: 24, end: range.upperBound)
        // The block header is version 2 (Zstandard); the type byte is reserved for alternate codecs.
        guard header[8] == 2, header[9] == 1, header[10] == 0, (14...32).contains(header[11]),
              little(header[16..<24]) == expectedSize else { throw Issue.invalidBlocks }
        let blockSize = UInt64(1) << header[11]
        let count = little(header[12..<16])
        let expectedBlocks = (expectedSize - 1) / blockSize + 1
        guard count == expectedBlocks, count * 4 <= 32 * 1024 * 1024 else { throw Issue.invalidBlocks }
        let tableOffset = range.lowerBound + 24
        let table = try read(file, at: tableOffset, count: Int(count * 4), end: range.upperBound)
        let dataOffset = tableOffset + UInt64(table.count)
        var lengthRemaining = expectedSize
        var storedRemaining = range.upperBound - dataOffset
        var lengths: [UInt32] = []
        lengths.reserveCapacity(Int(count))
        for index in stride(from: 0, to: table.count, by: 4) {
            let length = little(table[index..<(index + 4)])
            let full = min(blockSize, lengthRemaining)
            guard length > 0, length <= full, length <= storedRemaining else { throw Issue.invalidBlocks }
            lengths.append(UInt32(length))
            lengthRemaining -= full
            storedRemaining -= length
        }
        guard lengthRemaining == 0, storedRemaining == 0 else { throw Issue.invalidBlocks }
        return .blocks(offset: dataOffset, size: blockSize, lengths: lengths)
    }

    private static func decode(_ file: FileHandle, range: Range<UInt64>, expected: UInt64,
                               stream: OpaquePointer, writer: inout Writer) throws {
        let marker = try read(file, at: range.lowerBound, count: 4, end: range.upperBound)
        guard marker.elementsEqual(zstdMagic), hs_zstd_reset_stream(stream) else { throw Issue.invalidStream }
        try file.seek(toOffset: range.lowerBound)
        var remaining = range.upperBound - range.lowerBound
        var input = Data()
        var cursor = 0
        var output = Data(count: chunkSize)
        let outputCapacity = output.count
        var decoded: UInt64 = 0

        while true {
            try Task.checkCancellation()
            if cursor == input.count, remaining > 0 {
                let length = Int(min(remaining, UInt64(chunkSize)))
                guard let next = try file.read(upToCount: length), next.count == length else { throw Issue.truncated }
                remaining -= UInt64(length)
                input = next
                cursor = 0
            }
            var consumed = 0
            var produced = 0
            let status = input.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    hs_zstd_decode_stream(stream, source.baseAddress?.advanced(by: cursor), source.count - cursor,
                                          &consumed, destination.baseAddress, outputCapacity, &produced)
                }
            }
            cursor += consumed
            guard status >= 0, UInt64(produced) <= expected - decoded else { throw Issue.invalidStream }
            decoded += UInt64(produced)
            if produced > 0 {
                try output.withUnsafeBytes { bytes in
                    try writer.append(UnsafeRawBufferPointer(start: bytes.baseAddress, count: produced))
                }
            }
            if status == 0 {
                guard remaining == 0, cursor == input.count, decoded == expected else { throw Issue.invalidStream }
                return
            }
            guard consumed > 0 || produced > 0 else { throw Issue.invalidStream }
        }
    }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int, end: UInt64) throws -> Data {
        guard offset <= end, UInt64(count) <= end - offset else { throw Issue.truncated }
        if count == 0 { return Data() }
        try file.seek(toOffset: offset)
        guard let data = try file.read(upToCount: count), data.count == count else { throw Issue.truncated }
        return data
    }

    private static func little(_ bytes: Data.SubSequence) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private struct Writer {
        let sections: [Section]
        let output: FileHandle
        var hash = SHA256()
        var position = SwitchNCZ.ncaHeaderSize
        private var index = 0
        private var ctr: CTR?

        mutating func append(_ bytes: UnsafeRawBufferPointer) throws {
            var consumed = 0
            while consumed < bytes.count {
                guard sections.indices.contains(index) else { throw Issue.invalidStream }
                let section = sections[index]
                let count = Int(min(UInt64(bytes.count - consumed), section.range.upperBound - position))
                let chunk = UnsafeRawBufferPointer(rebasing: bytes[consumed..<(consumed + count)])
                let data: Data
                switch section.encryption {
                case .none:
                    data = Data(chunk)
                case .ctr(let key, let nonce):
                    let cipher = try ctr ?? CTR(key: key, nonce: nonce, offset: position)
                    ctr = cipher
                    data = try cipher.encrypt(chunk)
                }
                hash.update(data: data)
                try output.write(contentsOf: data)
                position += UInt64(count)
                consumed += count
                if position == section.range.upperBound {
                    index += 1
                    ctr = nil
                }
            }
        }
    }

    private final class CTR {
        private let cryptor: CCCryptorRef

        init(key: Data, nonce: Data, offset: UInt64) throws {
            var counter = (offset / 16).bigEndian
            let iv = nonce + withUnsafeBytes(of: &counter) { Data($0) }
            var reference: CCCryptorRef?
            let status = key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { counterBytes in
                    CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                                            CCPadding(ccNoPadding), counterBytes.baseAddress, keyBytes.baseAddress,
                                            keyBytes.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &reference)
                }
            }
            guard status == kCCSuccess, let reference else { throw Issue.unsupportedEncryption }
            cryptor = reference
            let displacement = Int(offset % 16)
            if displacement > 0 {
                try Data(count: displacement).withUnsafeBytes { _ = try encrypt($0) }
            }
        }

        deinit { CCCryptorRelease(cryptor) }

        func encrypt(_ bytes: UnsafeRawBufferPointer) throws -> Data {
            var output = Data(count: bytes.count)
            var count = 0
            let status = output.withUnsafeMutableBytes { destination in
                CCCryptorUpdate(cryptor, bytes.baseAddress, bytes.count, destination.baseAddress, destination.count, &count)
            }
            guard status == kCCSuccess, count == bytes.count else { throw Issue.invalidStream }
            return output
        }
    }
}

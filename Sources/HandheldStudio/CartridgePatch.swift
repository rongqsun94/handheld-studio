import Foundation

enum CartridgePatch {
    enum Format: String, CaseIterable, Sendable {
        case ips, ips32, ups, bps

        fileprivate var signature: [UInt8] {
            switch self {
            case .ips: Array("PATCH".utf8)
            case .ips32: Array("IPS32".utf8)
            case .ups: Array("UPS1".utf8)
            case .bps: Array("BPS1".utf8)
            }
        }
    }

    enum Failure: LocalizedError, Equatable {
        case incorrectFormat
        case malformed
        case invalidPatchChecksum
        case incorrectSource
        case invalidTargetChecksum
        case outputTooLarge

        var errorDescription: String? {
            switch self {
            case .incorrectFormat: "补丁内容与文件扩展名不符。"
            case .malformed: "补丁内容不完整或包含无效的读写位置。"
            case .invalidPatchChecksum: "补丁文件的校验值不符。"
            case .incorrectSource: "当前游戏文件与补丁要求的原始版本不符。"
            case .invalidTargetChecksum: "应用补丁后的校验值不符。"
            case .outputTooLarge: "应用补丁后的游戏文件超过此平台支持的大小。"
            }
        }
    }

    static func apply(_ patch: Data, format: Format, to source: Data, maximumOutputSize: Int) throws -> Data {
        guard maximumOutputSize >= 0 else { throw Failure.outputTooLarge }
        return try patch.withUnsafeBytes { patchBytes in
            try source.withUnsafeBytes { sourceBytes in
                let signature = format.signature
                guard patchBytes.starts(with: signature) else { throw Failure.incorrectFormat }
                try Task.checkCancellation()

                switch format {
                case .ips, .ips32:
                    return try applyIPS(patchBytes, source: sourceBytes, start: signature.count,
                                        layout: format == .ips32 ? .extended : .classic, maximum: maximumOutputSize)
                case .ups, .bps:
                    let footer = try Checksums(patchBytes, headerSize: signature.count)
                    var reader = Reader(patchBytes, start: signature.count, end: footer.start)
                    guard try reader.number() == sourceBytes.count else { throw Failure.incorrectSource }
                    let targetSize = try reader.number()
                    guard targetSize <= maximumOutputSize else { throw Failure.outputTooLarge }
                    guard try crc32(sourceBytes, count: sourceBytes.count) == footer.source else { throw Failure.incorrectSource }
                    var target = Data(count: targetSize)
                    try target.withUnsafeMutableBytes { output in
                        if format == .ups {
                            try applyUPS(&reader, source: sourceBytes, target: output)
                        } else {
                            try applyBPS(&reader, source: sourceBytes, target: output)
                        }
                        guard try crc32(UnsafeRawBufferPointer(output), count: output.count) == footer.target else {
                            throw Failure.invalidTargetChecksum
                        }
                    }
                    return target
                }
            }
        }
    }

    private enum IPSLayout {
        case classic, extended

        var offsetWidth: Int { self == .extended ? 4 : 3 }
        var terminator: Int { self == .extended ? 0x45454F46 : 0x454F46 } // EEOF / EOF
    }

    private static func applyIPS(_ patch: UnsafeRawBufferPointer, source: UnsafeRawBufferPointer, start: Int,
                                 layout: IPSLayout, maximum: Int) throws -> Data {
        // The optional trailer can discard writes beyond the final file size.
        let finalSize = try readIPS(patch, start: start, sourceSize: source.count, layout: layout) { _, _ in }
        guard finalSize <= maximum else { throw Failure.outputTooLarge }
        var target = Data(count: finalSize)
        try target.withUnsafeMutableBytes { output in
            copy(source, from: 0, to: output, at: 0, count: min(source.count, finalSize))
            _ = try readIPS(patch, start: start, sourceSize: source.count, layout: layout) { destination, payload in
                guard destination < finalSize else { return }
                let count = min(payload.count, finalSize - destination)
                switch payload {
                case .bytes(let range):
                    copy(patch, from: range.lowerBound, to: output, at: destination, count: count)
                case .repeated(let value, _):
                    output.baseAddress!.advanced(by: destination)
                        .initializeMemory(as: UInt8.self, repeating: value, count: count)
                }
            }
        }
        return target
    }

    private enum IPSPayload {
        case bytes(Range<Int>)
        case repeated(UInt8, Int)

        var count: Int {
            switch self {
            case .bytes(let range): range.count
            case .repeated(_, let count): count
            }
        }
    }

    private static func readIPS(_ patch: UnsafeRawBufferPointer, start: Int, sourceSize: Int, layout: IPSLayout,
                                record: (Int, IPSPayload) -> Void) throws -> Int {
        var reader = Reader(patch, start: start, end: patch.count)
        var size = sourceSize
        let offsetWidth = layout.offsetWidth
        let terminator = layout.terminator
        while true {
            try Task.checkCancellation()
            let offset = try reader.bigEndian(offsetWidth)
            if offset == terminator { break }

            let length = try reader.bigEndian(2)
            let payload: IPSPayload
            if length > 0 {
                payload = .bytes(try reader.take(length))
            } else {
                let count = try reader.bigEndian(2)
                guard count > 0 else { throw Failure.malformed }
                payload = .repeated(try reader.byte(), count)
            }
            size = max(size, offset + payload.count)
            record(offset, payload)
        }
        if reader.remaining == offsetWidth { return try reader.bigEndian(offsetWidth) }
        guard reader.remaining == 0 else { throw Failure.malformed }
        return size
    }

    private static func applyUPS(_ reader: inout Reader, source: UnsafeRawBufferPointer,
                                 target: UnsafeMutableRawBufferPointer) throws {
        copy(source, from: 0, to: target, at: 0, count: min(source.count, target.count))
        let extent = max(source.count, target.count)
        var offset = 0
        while reader.remaining > 0 {
            try Task.checkCancellation()
            let skip = try reader.number()
            guard offset < extent, skip < extent - offset else { throw Failure.malformed }
            offset += skip

            var mask = try reader.byte()
            guard mask != 0 else { throw Failure.malformed }
            while mask != 0 {
                guard offset < extent else { throw Failure.malformed }
                if offset & 0xfffff == 0 { try Task.checkCancellation() }
                // A shrinking UPS patch can include the removed tail for reverse applications.
                if offset < target.count { target[offset] ^= mask }
                offset += 1
                mask = try reader.byte()
            }
            if reader.remaining > 0 {
                // The zero terminator also consumes an unchanged byte in the virtual image.
                guard offset < extent else { throw Failure.malformed }
                offset += 1
            }
        }
    }

    private static func applyBPS(_ reader: inout Reader, source: UnsafeRawBufferPointer,
                                 target: UnsafeMutableRawBufferPointer) throws {
        let metadataSize = try reader.number()
        _ = try reader.take(metadataSize)
        var output = 0
        var sourceRelative = 0
        var targetRelative = 0
        while reader.remaining > 0 {
            try Task.checkCancellation()
            let command = try reader.number()
            let count = (command >> 2) + 1
            guard count <= target.count - output else { throw Failure.malformed }

            switch command & 3 {
            case 0:
                guard output <= source.count, count <= source.count - output else { throw Failure.malformed }
                copy(source, from: output, to: target, at: output, count: count)
            case 1:
                let bytes = try reader.take(count)
                copy(reader.bytes, from: bytes.lowerBound, to: target, at: output, count: count)
            case 2:
                sourceRelative = try reader.relative(to: sourceRelative)
                guard sourceRelative <= source.count, count <= source.count - sourceRelative else { throw Failure.malformed }
                copy(source, from: sourceRelative, to: target, at: output, count: count)
                sourceRelative += count
            default:
                targetRelative = try reader.relative(to: targetRelative)
                guard targetRelative < output else { throw Failure.malformed }
                // Newly written bytes form part of the dictionary for an overlapping copy.
                let end = output + count
                var destination = output
                while destination < end {
                    let length = min(end - destination, destination - targetRelative)
                    copy(UnsafeRawBufferPointer(target), from: targetRelative, to: target, at: destination, count: length)
                    destination += length
                }
                targetRelative += count
            }
            output += count
        }
        guard output == target.count else { throw Failure.malformed }
    }

    private static func copy(_ source: UnsafeRawBufferPointer, from offset: Int,
                             to target: UnsafeMutableRawBufferPointer, at destination: Int, count: Int) {
        guard count > 0 else { return }
        target.baseAddress!.advanced(by: destination)
            .copyMemory(from: source.baseAddress!.advanced(by: offset), byteCount: count)
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        private var index: Int
        private let end: Int

        init(_ bytes: UnsafeRawBufferPointer, start: Int, end: Int) {
            self.bytes = bytes
            index = start
            self.end = end
        }

        var remaining: Int { end - index }

        mutating func take(_ count: Int) throws -> Range<Int> {
            guard count >= 0, count <= remaining else { throw Failure.malformed }
            let start = index
            index += count
            return start..<index
        }

        mutating func byte() throws -> UInt8 {
            bytes[try take(1).lowerBound]
        }

        mutating func bigEndian(_ width: Int) throws -> Int {
            try take(width).reduce(0) { ($0 << 8) | Int(bytes[$1]) }
        }

        mutating func number() throws -> Int {
            var value = 0
            var weight = 1
            while true {
                let next = try byte()
                let (chunk, productOverflow) = weight.multipliedReportingOverflow(by: Int(next & 0x7f))
                let (total, sumOverflow) = value.addingReportingOverflow(chunk)
                guard !productOverflow, !sumOverflow else { throw Failure.malformed }
                if next & 0x80 != 0 { return total }

                // UPS and BPS bias continuation bytes by one in the next base-128 digit.
                let (scale, scaleOverflow) = weight.multipliedReportingOverflow(by: 128)
                let (biased, biasOverflow) = total.addingReportingOverflow(scale)
                guard !scaleOverflow, !biasOverflow else { throw Failure.malformed }
                weight = scale
                value = biased
            }
        }

        mutating func relative(to base: Int) throws -> Int {
            let encoded = try number()
            let magnitude = encoded >> 1
            let (offset, overflow) = base.addingReportingOverflow(encoded & 1 == 0 ? magnitude : -magnitude)
            guard !overflow, offset >= 0 else { throw Failure.malformed }
            return offset
        }
    }

    private struct Checksums {
        let start: Int
        let source: UInt32
        let target: UInt32

        init(_ bytes: UnsafeRawBufferPointer, headerSize: Int) throws {
            guard bytes.count >= headerSize + 12 else { throw Failure.malformed }
            start = bytes.count - 12
            let encoded = bytes.loadUnaligned(fromByteOffset: start + 8, as: UInt32.self)
            guard try crc32(bytes, count: bytes.count - 4) == UInt32(littleEndian: encoded) else {
                throw Failure.invalidPatchChecksum
            }
            source = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start, as: UInt32.self))
            target = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 4, as: UInt32.self))
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { byte in
        (0..<8).reduce(UInt32(byte)) { crc, _ in
            (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xEDB88320)
        }
    }

    static func crc32(_ bytes: UnsafeRawBufferPointer, count: Int, seed: UInt32 = 0) throws -> UInt32 {
        guard (0...bytes.count).contains(count) else { throw Failure.malformed }
        var crc = ~seed
        var offset = 0
        while offset < count {
            try Task.checkCancellation()
            let end = offset + min(1024 * 1024, count - offset)
            for byte in bytes[offset..<end] {
                crc = (crc >> 8) ^ crcTable[Int(UInt8(truncatingIfNeeded: crc) ^ byte)]
            }
            offset = end
        }
        return ~crc
    }
}

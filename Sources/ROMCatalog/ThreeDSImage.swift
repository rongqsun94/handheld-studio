import CryptoKit
import Darwin
import Foundation
import ZstdDecoder

public enum ThreeDSFile {
    public static let extensions: Set<String> = [
        "3ds", "3dsx", "bcxi", "bcci", "cci", "cxi", "cia", "z3ds", "z3dsx", "zcci", "zcxi", "zcia"
    ]
    public static let compressedExtensions: Set<String> = ["z3ds", "z3dsx", "zcci", "zcxi", "zcia"]
    public static let packageExtensions: Set<String> = ["cia", "zcia"]

    public static func requiresInstallation(_ url: URL) -> Bool {
        packageExtensions.contains(url.pathExtension.lowercased())
    }

    public static func supportsRepresentationSwitch(_ url: URL) -> Bool {
        let suffix = url.pathExtension.lowercased()
        return extensions.contains(suffix) && !packageExtensions.contains(suffix) &&
            suffix != "bcxi" && suffix != "bcci"
    }

    public static func hasProgramOverrides(at url: URL) -> Bool {
        ["romfs", "exheader", "exefs", "exefsdir"].contains { suffix in
            FileManager.default.fileExists(atPath: url.appendingPathExtension(suffix).path)
        }
    }

    public static func isCompressedImage(_ url: URL) -> Bool {
        if compressedExtensions.contains(url.pathExtension.lowercased()) { return true }
        guard url.isFileURL else { return false }
        let token = url.startAccessingSecurityScopedResource()
        defer { if token { url.stopAccessingSecurityScopedResource() } }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var magic = [UInt8](repeating: 0, count: 4)
        return pread(descriptor, &magic, 4, 0) == 4 && magic.elementsEqual("Z3DS".utf8)
    }

    /// Matches the digest of the underlying file regardless of its Z3DS representation.
    public static func contentDigest(at url: URL) throws -> SHA256.Digest {
        try ThreeDSImage.withFile(url) { try $0.contentDigest() }
    }

    /// Addresses legacy states by the physical file hash and compares revisions by decoded content.
    public static func backupDigests(at url: URL) throws -> (content: SHA256.Digest, file: SHA256.Digest) {
        try ThreeDSImage.withFile(url) { image in
            let content = try image.contentDigest()
            return (content, try image.fileDigest(or: content))
        }
    }
}

/// A bounded reader for a plain 3DS file or independently compressed Zstandard frames.
final class ThreeDSImage {
    typealias Issue = ThreeDSGameInspection.Issue
    private let file: FileHandle
    private let frames: [Frame]
    private var cachedIndex: Int?
    private var cachedFrame = Data()
    let size: UInt64
    let compressedFormat: ThreeDSGameInspection.Format?

    private struct Frame {
        let offset: UInt64
        let length: UInt64
        let decodedOffset: UInt64
        let decodedLength: UInt64
        let checksum: UInt32?
    }

    static func withFile<T>(_ url: URL, _ work: (ThreeDSImage) throws -> T) throws -> T {
        let token = url.startAccessingSecurityScopedResource()
        defer { if token { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL else { throw Issue.unreadable }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Issue.unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var original = stat()
        guard fstat(descriptor, &original) == 0, original.st_mode & S_IFMT == S_IFREG, original.st_size >= 0 else {
            throw Issue.unreadable
        }
        let image = try ThreeDSImage(file: file, size: UInt64(original.st_size), extension: url.pathExtension.lowercased())
        let result = try work(image)
        var current = stat()
        guard fstat(descriptor, &current) == 0, current.st_size == original.st_size,
              current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { throw Issue.unreadable }
        return result
    }

    private init(file: FileHandle, size physicalSize: UInt64, extension suffix: String) throws {
        self.file = file
        let prefix = try Self.read(file, at: 0, length: min(physicalSize, 0x20), end: physicalSize)
        guard prefix.prefix(4).elementsEqual("Z3DS".utf8) else {
            guard !ThreeDSFile.compressedExtensions.contains(suffix) else { throw Issue.invalidHeader }
            size = physicalSize
            frames = []
            compressedFormat = nil
            return
        }
        guard prefix.count == 0x20 else { throw Issue.truncated }
        guard prefix[8] == 1, prefix[9] == 0 else { throw Issue.invalidHeader }
        let format: ThreeDSGameInspection.Format
        switch (Array(prefix[4..<8]), suffix) {
        case (Array("3DSX".utf8), "3dsx"), (Array("3DSX".utf8), "z3dsx"): format = .homebrew
        case (Array("NCSD".utf8), "cci"), (Array("NCSD".utf8), "3ds"),
             (Array("NCSD".utf8), "zcci"), (Array("NCSD".utf8), "z3ds"): format = .ncsd
        case (Array("NCCH".utf8), "cxi"), (Array("NCCH".utf8), "cci"), (Array("NCCH".utf8), "3ds"),
             (Array("NCCH".utf8), "zcxi"): format = .ncch
        case ([67, 73, 65, 0], "cia"), ([67, 73, 65, 0], "zcia"): format = .cia
        default: throw Issue.invalidHeader
        }

        let headerSize = Self.little(prefix[10..<12])
        let metadataSize = Self.little(prefix[12..<16])
        let compressedSize = Self.little(prefix[16..<24])
        let decodedSize = Self.little(prefix[24..<32])
        guard headerSize >= 0x20, metadataSize <= 1_048_576, decodedSize > 0, decodedSize <= UInt64(Int64.max),
              compressedSize >= 17 else { throw Issue.invalidHeader }
        let start = headerSize + metadataSize
        guard start <= physicalSize, compressedSize <= physicalSize - start else { throw Issue.truncated }
        guard compressedSize == physicalSize - start else { throw Issue.invalidHeader }
        if metadataSize > 0 {
            let metadata = try Self.read(file, at: headerSize, length: metadataSize, end: start)
            try Self.validateMetadata(metadata)
        }

        frames = try Self.readSeekTable(file, start: start, end: physicalSize, decodedSize: decodedSize)
        size = decodedSize
        compressedFormat = format
    }

    private static func validateMetadata(_ data: Data) throws {
        // Other metadata versions are ignored by Azahar. v1 ends in a four-byte terminator.
        guard data.first == 1 else { return }
        var offset = 1
        while offset + 4 <= data.count {
            let type = data[offset]
            let nameLength = Int(data[offset + 1])
            let dataLength = Int(little(data[(offset + 2)..<(offset + 4)]))
            offset += 4
            if type == 0 { return }
            guard nameLength + dataLength <= data.count - offset else { throw Issue.invalidMetadata }
            offset += nameLength + dataLength
        }
        throw Issue.invalidMetadata
    }

    private static func readSeekTable(_ file: FileHandle, start: UInt64, end: UInt64,
                                      decodedSize: UInt64) throws -> [Frame] {
        let footer = try read(file, at: end - 9, length: 9, end: end)
        let count = little(footer[0..<4])
        let hasChecksums = footer[4] & 0x80 != 0
        let stride: UInt64 = hasChecksums ? 12 : 8
        guard count > 0, footer[4] & 0x7c == 0, little(footer[5..<9]) == 0x8f92eab1 else {
            throw Issue.invalidHeader
        }
        let entriesSize = count * stride
        guard entriesSize <= 16 * 1024 * 1024, entriesSize + 17 <= end - start else { throw Issue.invalidHeader }
        let tableOffset = end - entriesSize - 17
        let table = try read(file, at: tableOffset, length: entriesSize + 8, end: end)
        guard little(table[0..<4]) == 0x184d2a5e, little(table[4..<8]) == entriesSize + 9 else {
            throw Issue.invalidHeader
        }

        var frames: [Frame] = []
        frames.reserveCapacity(Int(count))
        var offset = start
        var decodedOffset: UInt64 = 0
        for entry in 0..<Int(count) {
            let index = 8 + entry * Int(stride)
            let length = little(table[index..<(index + 4)])
            let decodedLength = little(table[(index + 4)..<(index + 8)])
            guard length > 0, length <= UInt64(HS_ZSTD_MAX_COMPRESSED_FRAME_SIZE), length <= tableOffset - offset,
                  decodedLength <= UInt64(HS_ZSTD_MAX_FRAME_SIZE), decodedLength <= decodedSize - decodedOffset else {
                throw Issue.invalidContent
            }
            let checksum = hasChecksums ? UInt32(little(table[(index + 8)..<(index + 12)])) : nil
            let frame = Frame(offset: offset, length: length, decodedOffset: decodedOffset,
                              decodedLength: decodedLength, checksum: checksum)
            if decodedLength == 0 {
                // A seekable stream can index empty data or skippable frames.
                let header = try read(file, at: offset, length: min(length, 8), end: tableOffset)
                if header.count == 8, (0x184d2a50...0x184d2a5f).contains(little(header[0..<4])) {
                    guard little(header[4..<8]) == length - 8,
                          checksum == nil || checksum == hs_zstd_seek_checksum(nil, 0) else { throw Issue.invalidContent }
                } else {
                    _ = try decode(file, frame: frame, end: tableOffset)
                }
            } else {
                frames.append(frame)
            }
            offset += length
            decodedOffset += decodedLength
        }
        guard offset == tableOffset, decodedOffset == decodedSize else { throw Issue.invalidContent }
        return frames
    }

    func read(at offset: UInt64, length: UInt64) throws -> Data {
        guard offset <= size, length <= size - offset, let count = Int(exactly: length) else { throw Issue.truncated }
        if frames.isEmpty { return try Self.read(file, at: offset, length: length, end: size) }
        guard length > 0 else { return Data() }
        var low = 0
        var high = frames.count
        while low < high {
            let middle = low + (high - low) / 2
            let frame = frames[middle]
            if frame.decodedOffset + frame.decodedLength <= offset { low = middle + 1 }
            else { high = middle }
        }
        var result = Data()
        result.reserveCapacity(count)
        var index = low
        var position = offset
        while result.count < count {
            let frame = frames[index]
            if cachedIndex != index {
                cachedFrame = try Self.decode(file, frame: frame, end: frame.offset + frame.length)
                cachedIndex = index
            }
            let from = Int(position - frame.decodedOffset)
            let available = min(cachedFrame.count - from, count - result.count)
            result.append(cachedFrame[from..<(from + available)])
            position += UInt64(available)
            index += 1
        }
        return result
    }

    fileprivate func contentDigest() throws -> SHA256.Digest {
        try Self.digest(size: size, read: read(at:length:))
    }

    fileprivate func fileDigest(or content: SHA256.Digest) throws -> SHA256.Digest {
        guard compressedFormat != nil else { return content }
        let end = try file.seekToEnd()
        return try Self.digest(size: end) { offset, length in
            try Self.read(file, at: offset, length: length, end: end)
        }
    }

    private static func digest(size: UInt64, read: (UInt64, UInt64) throws -> Data) throws -> SHA256.Digest {
        var hash = SHA256()
        var offset: UInt64 = 0
        while offset < size {
            try Task.checkCancellation()
            let length = min(size - offset, 1_048_576)
            hash.update(data: try read(offset, length))
            offset += length
        }
        return hash.finalize()
    }

    private static func decode(_ file: FileHandle, frame: Frame, end: UInt64) throws -> Data {
        let input = try read(file, at: frame.offset, length: frame.length, end: end)
        var data = Data(count: Int(frame.decodedLength))
        let decoded = data.withUnsafeMutableBytes { output in
            input.withUnsafeBytes { source in
                hs_zstd_decompress_frame(source.baseAddress, source.count, output.baseAddress, output.count)
            }
        }
        guard decoded else { throw Issue.invalidContent }
        if let checksum = frame.checksum {
            guard checksum == data.withUnsafeBytes({ hs_zstd_seek_checksum($0.baseAddress, $0.count) }) else {
                throw Issue.invalidContent
            }
        }
        return data
    }

    private static func read(_ file: FileHandle, at offset: UInt64, length: UInt64, end: UInt64) throws -> Data {
        guard offset <= end, length <= end - offset, let count = Int(exactly: length) else { throw Issue.truncated }
        guard count > 0 else { return Data() }
        try file.seek(toOffset: offset)
        guard let bytes = try file.read(upToCount: count), bytes.count == count else { throw Issue.truncated }
        return bytes
    }

    private static func little(_ bytes: Data) -> UInt64 { bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) } }
}

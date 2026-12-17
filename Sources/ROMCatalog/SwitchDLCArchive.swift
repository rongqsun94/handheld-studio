import CommonCrypto
import Darwin
import Foundation

public enum SwitchDLCArchive {
    public struct Entry: Hashable, Sendable {
        public let titleID: UInt64
        public let path: String
    }

    private struct Header {
        let name: String
        let type: UInt8
        let titleID: UInt64
        let rightsID: Data?

        func belongsToAddOn(for baseID: UInt64) -> Bool {
            titleID & ~0x1FFF == baseID && titleID & 0x1000 != 0
        }
    }

    public enum Issue: LocalizedError {
        case missingHeaderKey, unreadableHeader, noMatchingContent, mixedContent

        public var errorDescription: String? {
            switch self {
            case .missingHeaderKey: "请先在所选模拟器的系统资料中配置可读取的 NCA 头部密钥。"
            case .unreadableHeader: "无法读取包内的 NCA 头部。请检查文件和所选模拟器的系统资料。"
            case .noMatchingContent: "此包没有与这个本体 Title ID 匹配的 DLC。"
            case .mixedContent: "请选择单独的 DLC 包。这个文件还包含其他游戏内容。"
            }
        }
    }

    public enum ExternalDLC: Equatable {
        case none, standalone, extracted
    }

    public enum ExternalDLCIssue: LocalizedError, Equatable {
        case sourceChanged, destinationExists, exceedsLimit

        public var errorDescription: String? {
            switch self {
            case .sourceChanged: "读取期间 Switch 附加内容包发生变化。请重新启动游戏。"
            case .destinationExists: "Switch 附加内容临时文件已存在。请重新启动游戏。"
            case .exceedsLimit: "Switch 附加内容超出可用存储空间或文件大小限制。"
            }
        }
    }

    /// Builds an NSP from matching DLC records only when the original also contains other content.
    public static func prepareExternalDLC(_ archive: URL, keys: URL, titleID: UInt64,
                                          extractingTo destination: URL) throws -> ExternalDLC {
        try Task.checkCancellation()
        let baseID = titleID & ~0x1FFF
        guard baseID != 0 else { return .none }
        let access = archive.startAccessingSecurityScopedResource()
        defer { if access { archive.stopAccessingSecurityScopedResource() } }
        guard let file = regularFile(archive) else { throw Issue.unreadableHeader }
        defer { try? file.close() }
        var source = stat()
        guard fstat(file.fileDescriptor, &source) == 0, source.st_size >= 0 else { throw Issue.unreadableHeader }
        let table: SwitchContainerInspection.ContainerTable
        let headers: [Header]
        do {
            table = try SwitchContainerInspection.contentTable(in: file, for: archive, end: UInt64(source.st_size))
            let ranges = table.ranges.filter { $0.key.lowercased().hasSuffix(".nca") && !$0.value.isEmpty }
            headers = try ranges.isEmpty ? [] : readHeaders(in: file, archives: ranges, key: headerKey(keys))
        } catch {
            try verifySource(file, at: archive, as: source)
            throw error
        }
        try verifySource(file, at: archive, as: source)
        let target = headers.filter { $0.belongsToAddOn(for: baseID) }
        guard target.contains(where: { $0.type == 5 }) else { return .none }
        if headers.allSatisfy({ $0.belongsToAddOn(for: baseID) && ($0.type == 1 || $0.type == 5) }) {
            return .standalone
        }

        let metadata = target.filter { $0.type == 1 && $0.name.hasSuffix(".cnmt.nca") }
        let data = target.filter { $0.type == 5 && $0.name.hasSuffix(".nca") }
        let completeIDs = Set(metadata.map(\.titleID)).intersection(data.map(\.titleID))
        guard !completeIDs.isEmpty else { return .none }
        let retained = (metadata + data).filter { completeIDs.contains($0.titleID) }
        let names = Set(retained.map(\.name))
        let rightsIDs = Set(retained.compactMap(\.rightsID))
        let entries = try table.entries.filter { entry in
            try Task.checkCancellation()
            if names.contains(entry.name) { return true }
            guard !rightsIDs.isEmpty, entry.name.hasSuffix(".tik"),
                  !entry.name.contains("/"), !entry.name.contains("\\"),
                  let rightsID = try ticketRightsID(entry, in: file) else { return false }
            return rightsIDs.contains(rightsID)
        }
        try writeExternalDLC(entries, from: file, source: source, archive: archive, to: destination)
        return .extracted
    }

    public static func inspect(_ archive: URL, keys: URL, titleID: UInt64,
                               requireDLCOnly: Bool = false) throws -> [Entry] {
        let baseID = titleID & ~0x1FFF
        var matches: [Entry] = []
        for header in try readHeaders(in: archive, keys: keys) {
            let isMatchingID = header.belongsToAddOn(for: baseID)
            if header.type == 5 && isMatchingID {
                matches.append(Entry(titleID: header.titleID, path: "/\(header.name)"))
            } else if requireDLCOnly && !(header.type == 1 && isMatchingID) {
                throw Issue.mixedContent
            }
        }
        guard !matches.isEmpty else { throw Issue.noMatchingContent }
        return matches
    }

    public static func baseTitleID(_ archive: URL, keys: URL) throws -> String? {
        let ids = Set(try headers(in: archive, keys: keys, allowDirectNCA: true)
            .filter { $0.type == 0 }.map { $0.titleID & ~0x1FFF })
        guard ids.count == 1, let id = ids.first, id != 0 else { return nil }
        return String(format: "%016llX", id)
    }

    public static func containsUpdate(_ archive: URL, keys: URL, baseTitleID: UInt64) throws -> Bool {
        guard SwitchUpdateIdentification.isBaseTitleID(baseTitleID) else { return false }
        let contents = try headers(in: archive, keys: keys)
        return SwitchUpdateIdentification.classify(contents, baseTitleID: baseTitleID) == .matchingUpdate
    }

    static func headers(in archive: URL, keys: URL?, allowDirectNCA: Bool = false) throws
        -> [(name: String, type: UInt8, titleID: UInt64)] {
        try readHeaders(in: archive, keys: keys, allowDirectNCA: allowDirectNCA)
            .map { ($0.name, $0.type, $0.titleID) }
    }

    private static func readHeaders(in archive: URL, keys: URL?, allowDirectNCA: Bool = false) throws -> [Header] {
        let token = archive.startAccessingSecurityScopedResource()
        defer { if token { archive.stopAccessingSecurityScopedResource() } }
        guard let file = regularFile(archive) else { throw Issue.unreadableHeader }
        defer { try? file.close() }
        let archives: [String: Range<UInt64>]
        if allowDirectNCA, archive.pathExtension.lowercased() == "nca" {
            let length = try file.seekToEnd()
            guard length >= 0xC00 else { throw Issue.unreadableHeader }
            archives = ["program.nca": 0..<length]
        } else {
            archives = try SwitchContainerInspection.contentArchives(in: file, for: archive)
        }
        guard !archives.isEmpty else { throw Issue.noMatchingContent }
        guard let keys else { throw Issue.missingHeaderKey }
        return try readHeaders(in: file, archives: archives, key: headerKey(keys))
    }

    private static func readHeaders(in file: FileHandle, archives: [String: Range<UInt64>],
                                    key: [UInt8]) throws -> [Header] {
        try archives.sorted(by: { $0.key < $1.key }).map { name, range in
            try Task.checkCancellation()
            guard range.upperBound - range.lowerBound >= 0xC00,
                  !name.contains("/"), !name.contains("\\") else { throw Issue.unreadableHeader }
            try file.seek(toOffset: range.lowerBound + 0x200)
            guard let encrypted = try file.read(upToCount: 0x200), encrypted.count == 0x200 else {
                throw Issue.unreadableHeader
            }
            let header = try decryptHeaderSector([UInt8](encrypted), key: key)
            let magic = String(decoding: header.prefix(4), as: UTF8.self)
            let size = littleEndian(header[8..<16])
            guard ["NCA3", "NCA2"].contains(magic), size >= 0xC00,
                  size <= range.upperBound - range.lowerBound else { throw Issue.unreadableHeader }
            let rightsID = header[0x30..<0x40]
            return Header(name: name, type: header[5], titleID: littleEndian(header[16..<24]),
                          rightsID: rightsID.contains(where: { $0 != 0 }) ? Data(rightsID) : nil)
        }
    }

    private static func ticketRightsID(_ entry: SwitchContainerInspection.TableEntry,
                                       in file: FileHandle) throws -> Data? {
        guard entry.range.upperBound - entry.range.lowerBound >= 4 else { return nil }
        let signature = try SwitchContainerInspection.read(file, at: entry.range.lowerBound, length: 4,
                                                          end: entry.range.upperBound)
        let offset: UInt64
        switch SwitchContainerInspection.littleEndian(signature) {
        case 0x10000, 0x10003: offset = 0x3A0
        case 0x10001, 0x10004: offset = 0x2A0
        case 0x10002, 0x10005: offset = 0x1E0
        default: return nil
        }
        guard entry.range.upperBound - entry.range.lowerBound >= offset + 16 else { return nil }
        return try SwitchContainerInspection.read(file, at: entry.range.lowerBound + offset, length: 16,
                                                  end: entry.range.upperBound)
    }

    private static func writeExternalDLC(_ entries: [SwitchContainerInspection.TableEntry], from input: FileHandle,
                                         source: stat, archive: URL, to destination: URL) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "nsp" else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var previousEnd: UInt64 = 0
        for entry in entries.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard entry.range.lowerBound >= previousEnd else { throw SwitchContainerInspection.Issue.invalidFileTable }
            previousEnd = entry.range.upperBound
        }
        var records = Data()
        var names = Data()
        var payloadSize: UInt64 = 0
        for entry in entries {
            let length = entry.range.upperBound - entry.range.lowerBound
            appendLittleEndian(payloadSize, to: &records)
            appendLittleEndian(length, to: &records)
            appendLittleEndian(UInt32(names.count), to: &records)
            appendLittleEndian(UInt32(0), to: &records)
            names.append(contentsOf: entry.name.utf8)
            names.append(0)
            payloadSize += length
            guard names.count <= 4 * 1024 * 1024 else { throw ExternalDLCIssue.exceedsLimit }
        }
        let padding = (0x10 - (16 + records.count + names.count) % 0x10) % 0x10
        names.append(Data(repeating: 0, count: padding))
        var header = Data("PFS0".utf8)
        appendLittleEndian(UInt32(entries.count), to: &header)
        appendLittleEndian(UInt32(names.count), to: &header)
        appendLittleEndian(UInt32(0), to: &header)
        header.append(records)
        header.append(names)
        let outputSize = payloadSize + UInt64(header.count)
        let parent = destination.deletingLastPathComponent()
        let capacity = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard names.count <= 4 * 1024 * 1024, outputSize <= UInt64(Int64.max),
              capacity.flatMap(UInt64.init(exactly:)).map({ $0 >= outputSize }) ?? true else {
            throw ExternalDLCIssue.exceedsLimit
        }
        try Task.checkCancellation()
        try verifySource(input, at: archive, as: source)

        let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            if errno == EEXIST { throw ExternalDLCIssue.destinationExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var complete = false
        defer {
            if !complete {
                var opened = stat()
                var named = stat()
                if fstat(descriptor, &opened) == 0, lstat(destination.path, &named) == 0,
                   opened.st_dev == named.st_dev, opened.st_ino == named.st_ino {
                    try? FileManager.default.removeItem(at: destination)
                }
            }
            try? output.close()
        }
        try output.write(contentsOf: header)
        for entry in entries {
            try input.seek(toOffset: entry.range.lowerBound)
            var remaining = entry.range.upperBound - entry.range.lowerBound
            while remaining > 0 {
                try Task.checkCancellation()
                guard let block = try input.read(upToCount: Int(min(remaining, 1_048_576))), !block.isEmpty else {
                    throw ExternalDLCIssue.sourceChanged
                }
                try output.write(contentsOf: block)
                remaining -= UInt64(block.count)
            }
        }
        try output.synchronize()
        try verifySource(input, at: archive, as: source)
        try Task.checkCancellation()
        complete = true
    }

    private static func verifySource(_ file: FileHandle, at url: URL, as original: stat) throws {
        var current = stat()
        var named = stat()
        guard fstat(file.fileDescriptor, &current) == 0, stat(url.path, &named) == 0,
              named.st_dev == original.st_dev, named.st_ino == original.st_ino,
              current.st_size == original.st_size,
              current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else {
            throw ExternalDLCIssue.sourceChanged
        }
    }

    private static func appendLittleEndian<Integer: FixedWidthInteger>(_ value: Integer, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func headerKey(_ url: URL) throws -> [UInt8] {
        let token = url.startAccessingSecurityScopedResource()
        defer { if token { url.stopAccessingSecurityScopedResource() } }
        guard let file = regularFile(url) else { throw Issue.missingHeaderKey }
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 1_048_577), data.count <= 1_048_576,
              let contents = String(data: data, encoding: .utf8) else { throw Issue.missingHeaderKey }
        for line in contents.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == "header_key" else { continue }
            let value = Array(pair[1].trimmingCharacters(in: .whitespaces))
            guard value.count == 64, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { break }
            return stride(from: 0, to: value.count, by: 2).compactMap {
                UInt8(String(value[$0...($0 + 1)]), radix: 16)
            }
        }
        throw Issue.missingHeaderKey
    }

    private static func regularFile(_ url: URL) -> FileHandle? {
        guard url.isFileURL else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func decryptHeaderSector(_ input: [UInt8], key: [UInt8]) throws -> [UInt8] {
        // NCA header fields are in sector 1. Its XTS data unit number is encoded big-endian.
        var sector = [UInt8](repeating: 0, count: 16)
        sector[15] = 1
        var tweak = try aes(sector, key: Array(key.suffix(16)), operation: CCOperation(kCCEncrypt))
        var tweaks = [UInt8]()
        tweaks.reserveCapacity(input.count)
        for _ in stride(from: 0, to: input.count, by: 16) {
            tweaks.append(contentsOf: tweak)
            var carry: UInt8 = 0
            for index in tweak.indices {
                let next = tweak[index] >> 7
                tweak[index] = (tweak[index] &<< 1) | carry
                carry = next
            }
            if carry != 0 { tweak[0] ^= 0x87 }
        }
        let blocks = zip(input, tweaks).map { $0.0 ^ $0.1 }
        let decoded = try aes(blocks, key: Array(key.prefix(16)), operation: CCOperation(kCCDecrypt))
        return zip(decoded, tweaks).map { $0.0 ^ $0.1 }
    }

    private static func aes(_ input: [UInt8], key: [UInt8], operation: CCOperation) throws -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count)
        var written = 0
        let status = output.withUnsafeMutableBytes { result in
            input.withUnsafeBytes { source in
                key.withUnsafeBytes { secret in
                    CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                            secret.baseAddress, secret.count, nil, source.baseAddress, source.count,
                            result.baseAddress, result.count, &written)
                }
            }
        }
        guard status == kCCSuccess, written == input.count else { throw Issue.unreadableHeader }
        return output
    }

    private static func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

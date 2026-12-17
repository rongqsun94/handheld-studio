import CryptoKit
import Darwin
import Foundation

/// Restores the cartridge or package that the Switch engines can read. NCZ restores
/// each original NCA byte. A repacked XCZ can have a different outer card layout.
public enum SwitchCompressedArchive {
    public enum Issue: LocalizedError, Equatable {
        case unsupportedFormat, invalidLayout, exceedsLimit, sourceChanged, destinationExists

        public var errorDescription: String? {
            switch self {
            case .unsupportedFormat: "请选择 NSZ 或 XCZ，并输出为对应的 NSP 或 XCI。"
            case .invalidLayout: "压缩备份的文件目录或卡带分区无效。"
            case .exceedsLimit: "解包后的 Switch 备份超出可用大小。"
            case .sourceChanged: "读取期间 Switch 压缩备份发生变化。"
            case .destinationExists: "解包目标已存在。"
            }
        }
    }

    /// Builds a bounded plan before creating the output, which must not already exist.
    @discardableResult
    public static func expand(_ source: URL, to destination: URL, maximumOutputSize: UInt64? = nil) throws -> UInt64 {
        guard source.isFileURL, destination.isFileURL,
              let format = Format(rawValue: source.pathExtension.lowercased()),
              destination.pathExtension.lowercased() == format.outputExtension else {
            throw Issue.unsupportedFormat
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let inputDescriptor = open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard inputDescriptor >= 0 else { throw currentPOSIXError() }
        let input = FileHandle(fileDescriptor: inputDescriptor, closeOnDealloc: true)
        defer { try? input.close() }
        let sourceInfo = try regularStatus(input)
        let sourceSize = UInt64(sourceInfo.st_size)
        let plan = try Plan(file: input, length: sourceSize, format: format)
        guard plan.size <= (maximumOutputSize ?? UInt64(Int64.max)) else { throw Issue.exceedsLimit }
        try Task.checkCancellation()

        let outputDescriptor = open(destination.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard outputDescriptor >= 0 else {
            if errno == EEXIST { throw Issue.destinationExists }
            throw currentPOSIXError()
        }
        let output = FileHandle(fileDescriptor: outputDescriptor, closeOnDealloc: true)
        var complete = false
        defer {
            if !complete {
                var opened = stat()
                var named = stat()
                if fstat(outputDescriptor, &opened) == 0, lstat(destination.path, &named) == 0,
                   opened.st_dev == named.st_dev, opened.st_ino == named.st_ino {
                    try? FileManager.default.removeItem(at: destination)
                }
            }
            try? output.close()
        }
        // Allocate the logical extent so a hashed region that includes final padding is readable.
        try output.truncate(atOffset: plan.size)
        try output.seek(toOffset: 0)
        try plan.write(from: input, to: output)
        try Task.checkCancellation()
        let after = try regularStatus(input)
        guard sourceInfo.st_size == after.st_size,
              sourceInfo.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              sourceInfo.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              sourceInfo.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              sourceInfo.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw Issue.sourceChanged
        }
        try output.synchronize()
        complete = true
        return plan.size
    }

    private enum Format: String {
        case nsz, xcz

        var outputExtension: String { self == .nsz ? "nsp" : "xci" }
    }

    private struct Plan {
        let content: Content
        let card: Inspection.CardLayout?
        let size: UInt64

        init(file: FileHandle, length: UInt64, format: Format) throws {
            switch format {
            case .nsz:
                let table = try Inspection.table(in: file, from: 0, through: length, format: .pfs)
                let layout = try TablePlan(file: file, table, hashed: false)
                guard layout.hasContentArchive else { throw Issue.invalidLayout }
                card = nil
                content = layout.changed ? .table(layout) : .copy(0..<length)
                size = content.size
            case .xcz:
                let layout = try Inspection.cardLayout(in: file, end: length, compressed: true)
                guard (layout.partitionOffset - layout.headerOffset).isMultiple(of: 0x200),
                      layout.partitions.entries.contains(where: { $0.name == "secure" }) else {
                    throw Issue.invalidLayout
                }
                let table = try TablePlan(file: file, layout.partitions, hashed: true, isRootPartition: true)
                if table.changed || Inspection.littleEndian(layout.header[0x130..<0x138]) !=
                    layout.partitionOffset - layout.headerOffset ||
                    Inspection.littleEndian(layout.header[0x138..<0x140]) != UInt64(table.header.count) ||
                    layout.partitions.entries.contains(where: { entry in
                        Inspection.littleEndian(layout.partitions.header[(entry.recordOffset + 8)..<(entry.recordOffset + 16)]) !=
                            entry.range.upperBound - entry.range.lowerBound
                    }) {
                    card = layout
                    content = .table(table)
                    size = try add(layout.partitionOffset, table.size)
                    guard size <= UInt64(Int64.max),
                          UInt32(exactly: (size - layout.headerOffset) / 0x200 - 1) != nil else {
                        throw Issue.invalidLayout
                    }
                } else {
                    card = nil
                    content = .copy(0..<length)
                    size = length
                }
            }
        }

        func write(from input: FileHandle, to output: FileHandle) throws {
            if let card {
                try copy(from: input, range: 0..<card.partitionOffset, to: output)
            }
            try content.write(from: input, to: output)
            guard let card, case let .table(table) = content,
                  let secure = table.entries.first(where: { $0.name == "secure" }) else { return }
            let root = try Inspection.read(output, at: card.partitionOffset,
                                           length: UInt64(table.header.count), end: size)
            let secureOffset = try add(card.partitionOffset - card.headerOffset, secure.offset)
            guard secureOffset.isMultiple(of: 0x200), let securePage = UInt32(exactly: secureOffset / 0x200),
                  securePage > 0, let endPage = UInt32(exactly: (size - card.headerOffset) / 0x200 - 1) else {
                throw Issue.invalidLayout
            }
            var header = card.header
            writeInteger(securePage, in: &header, at: 0x104)
            writeInteger(endPage, in: &header, at: 0x118)
            writeInteger(securePage - 1, in: &header, at: 0x18c)
            writeInteger(card.partitionOffset - card.headerOffset, in: &header, at: 0x130)
            writeInteger(UInt64(table.header.count), in: &header, at: 0x138)
            var oldWithRegion = card.partitions.header
            oldWithRegion.append(1)
            var digestInput = root
            if SHA256.hash(data: oldWithRegion).elementsEqual(header[0x140..<0x160]) {
                digestInput.append(1)
            }
            header.replaceSubrange(0x140..<0x160, with: Array(SHA256.hash(data: digestInput)))
            try output.seek(toOffset: card.headerOffset)
            try output.write(contentsOf: header)
        }
    }

    private typealias Inspection = SwitchContainerInspection

    private enum Content {
        case copy(Range<UInt64>)
        case ncz(SwitchNCZ)
        indirect case table(TablePlan)

        var size: UInt64 {
            switch self {
            case .copy(let range): range.upperBound - range.lowerBound
            case .ncz(let archive): archive.size
            case .table(let table): table.size
            }
        }

        var changed: Bool {
            switch self {
            case .copy: false
            case .ncz: true
            case .table(let table): table.changed
            }
        }

        func write(from input: FileHandle, to output: FileHandle) throws {
            switch self {
            case .copy(let range): try SwitchCompressedArchive.copy(from: input, range: range, to: output)
            case .ncz(let archive): _ = try archive.write(from: input, to: output)
            case .table(let table): try table.write(from: input, to: output)
            }
        }
    }

    private struct TablePlan {
        struct Entry {
            let name: String
            let content: Content
            let offset: UInt64
            let record: Int
        }

        let header: Data
        let entries: [Entry]
        let size: UInt64
        let hashed: Bool

        var changed: Bool { entries.contains { $0.content.changed } }
        var hasContentArchive: Bool {
            entries.contains { $0.name.lowercased().hasSuffix(".nca") && $0.content.size != 0 }
        }

        init(file: FileHandle, _ table: Inspection.ContainerTable, hashed: Bool, isRootPartition: Bool = false) throws {
            self.hashed = hashed
            var rebuilt = table.header
            let headerSize = UInt64(rebuilt.count)
            var cursor = headerSize
            var plan: [Entry] = []
            var seen: Set<String> = []
            let physicalOrder = table.entries.sorted {
                ($0.range.lowerBound, $0.range.upperBound, $0.recordOffset) <
                ($1.range.lowerBound, $1.range.upperBound, $1.recordOffset)
            }
            var previousEnd: UInt64 = 0
            for entry in physicalOrder {
                try Task.checkCancellation()
                guard entry.range.lowerBound >= previousEnd, entry.name != ".", entry.name != "..",
                      !entry.name.contains("/"), !entry.name.contains("\\") else { throw Issue.invalidLayout }
                previousEnd = entry.range.upperBound
                var name = entry.name
                let content: Content
                if isRootPartition && ["secure", "normal", "update", "logo"].contains(name) {
                    let partition = try Inspection.table(in: file, from: entry.range.lowerBound,
                                                         through: entry.range.upperBound, format: .hfs)
                    let nested = try TablePlan(file: file, partition, hashed: true)
                    if name == "secure", !nested.hasContentArchive { throw Issue.invalidLayout }
                    content = nested.changed ? .table(nested) : .copy(entry.range)
                } else if name.lowercased().hasSuffix(".ncz") {
                    guard !isRootPartition, !entry.range.isEmpty else { throw Issue.invalidLayout }
                    let extensionByte = entry.nameOffset + name.utf8.count - 1
                    name = String(name.dropLast()) + (rebuilt[extensionByte] == 0x5a ? "A" : "a")
                    rebuilt[extensionByte] = rebuilt[extensionByte] == 0x5a ? 0x41 : 0x61
                    content = .ncz(try SwitchNCZ(file: file, range: entry.range))
                } else {
                    content = .copy(entry.range)
                }
                guard seen.insert(name.lowercased()).inserted else { throw Issue.invalidLayout }
                if hashed { cursor = try alignToPage(cursor) }
                writeInteger(cursor - headerSize, in: &rebuilt, at: entry.recordOffset)
                writeInteger(content.size, in: &rebuilt, at: entry.recordOffset + 8)
                plan.append(Entry(name: name, content: content, offset: cursor, record: entry.recordOffset))
                cursor = try add(cursor, content.size)
            }
            entries = plan
            header = rebuilt
            size = hashed ? try alignToPage(cursor) : cursor
        }

        func write(from input: FileHandle, to output: FileHandle) throws {
            let base = try output.offset()
            try output.write(contentsOf: header)
            for entry in entries {
                try Task.checkCancellation()
                let offset = try add(base, entry.offset)
                try output.seek(toOffset: offset)
                try entry.content.write(from: input, to: output)
                guard try output.offset() == add(offset, entry.content.size) else { throw Issue.invalidLayout }
            }
            if hashed {
                var updated = header
                for entry in entries where entry.content.changed {
                    try Task.checkCancellation()
                    let existing = Inspection.littleEndian(updated[(entry.record + 20)..<(entry.record + 24)])
                    let defaultCount: UInt64
                    if case let .table(table) = entry.content { defaultCount = UInt64(table.header.count) }
                    else { defaultCount = 0x200 }
                    let count = min(existing == 0 ? defaultCount : existing, entry.content.size)
                    let offset = try add(base, entry.offset)
                    let checksum = try digest(in: output, offset: offset, count: count)
                    writeInteger(UInt32(count), in: &updated, at: entry.record + 20)
                    updated.replaceSubrange((entry.record + 32)..<(entry.record + 64), with: Array(checksum))
                }
                try output.seek(toOffset: base)
                try output.write(contentsOf: updated)
            }
            try output.seek(toOffset: add(base, size))
        }
    }

    private static func writeInteger<Integer: FixedWidthInteger>(_ value: Integer, in data: inout Data, at offset: Int) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { bytes in
            data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
    }

    private static func regularStatus(_ file: FileHandle) throws -> stat {
        var metadata = stat()
        guard fstat(file.fileDescriptor, &metadata) == 0 else { throw currentPOSIXError() }
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size >= 0 else { throw Issue.invalidLayout }
        return metadata
    }

    private static func currentPOSIXError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func add(_ first: UInt64, _ second: UInt64) throws -> UInt64 {
        let (total, overflow) = first.addingReportingOverflow(second)
        guard !overflow, total <= UInt64(Int64.max) else { throw Issue.invalidLayout }
        return total
    }

    private static func alignToPage(_ size: UInt64) throws -> UInt64 {
        try add(size, 0x1ff) & ~0x1ff
    }

    private static func forEachBlock(in file: FileHandle, offset: UInt64, count: UInt64,
                                     _ handler: (Data) throws -> Void) throws {
        try file.seek(toOffset: offset)
        var remaining = count
        while remaining != 0 {
            try Task.checkCancellation()
            let request = Int(min(remaining, 1_048_576))
            guard let bytes = try file.read(upToCount: request), !bytes.isEmpty else { throw Issue.invalidLayout }
            try handler(bytes)
            remaining -= UInt64(bytes.count)
        }
    }

    private static func copy(from input: FileHandle, range: Range<UInt64>, to output: FileHandle) throws {
        try forEachBlock(in: input, offset: range.lowerBound, count: range.upperBound - range.lowerBound) {
            try output.write(contentsOf: $0)
        }
    }

    private static func digest(in file: FileHandle, offset: UInt64, count: UInt64) throws -> SHA256.Digest {
        var hash = SHA256()
        try forEachBlock(in: file, offset: offset, count: count) { hash.update(data: $0) }
        return hash.finalize()
    }
}

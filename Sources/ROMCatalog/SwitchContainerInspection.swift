import Foundation

public struct SwitchContainerInspection: Codable, Sendable {
    public enum Format: String, Codable, Sendable {
        case nsp, xci

        init?(url: URL) { self.init(rawValue: url.pathExtension.lowercased()) }
    }

    public enum Issue: String, Codable, Sendable, Error {
        case invalidHeader, truncated, invalidFileTable, tableTooLarge, missingSecurePartition, emptyContent, unreadable
    }

    public let format: Format
    public private(set) var issue: Issue?
    public private(set) var entryCount: Int?
    public private(set) var contentArchiveCount: Int?
    public private(set) var hasCardInitialData: Bool?
    public private(set) var hasNormalPartition: Bool?
    public private(set) var hasStandaloneProgram: Bool?
    public private(set) var standaloneTitleID: String?

    public static func inspect(_ url: URL) -> Self? {
        guard let format = Format(url: url) else { return nil }
        var result = Self(format: format)
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw Issue.unreadable
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let end = try file.seekToEnd()
            switch format {
            case .nsp: try result.inspectPackage(file, end: end)
            case .xci: try result.inspectCard(file, end: end)
            }
        } catch let issue as Issue { result.issue = issue }
        catch { result.issue = .unreadable }
        return result
    }

    private mutating func inspectPackage(_ file: FileHandle, end: UInt64) throws {
        let entries = try Self.entries(in: file, from: 0, through: end, format: .pfs)
        let count = Self.archiveCount(in: entries)
        entryCount = entries.count
        contentArchiveCount = count
        if count == 0, let main = entries["main"], let meta = entries["main.npdm"],
           main.count >= 4, meta.count >= 4,
           try Self.read(file, at: main.lowerBound, length: 4, end: main.upperBound) == Data("NSO0".utf8),
           try Self.read(file, at: meta.lowerBound, length: 4, end: meta.upperBound) == Data("META".utf8) {
            hasStandaloneProgram = true
            standaloneTitleID = try Self.readTitleID(file, metadata: meta)
        }
        guard count > 0 || hasStandaloneProgram == true else { throw Issue.emptyContent }
    }

    private mutating func inspectCard(_ file: FileHandle, end: UInt64) throws {
        let partitions = try Self.cardPartitions(in: file, end: end, hasInitialData: &hasCardInitialData)
        hasNormalPartition = partitions["normal"] != nil
        let entries = try Self.secureEntries(in: file, partitions: partitions)
        entryCount = entries.count
        contentArchiveCount = Self.archiveCount(in: entries)
        guard contentArchiveCount != 0 else { throw Issue.emptyContent }
    }

    static func contentArchives(in file: FileHandle, for url: URL) throws -> [String: Range<UInt64>] {
        try contentTable(in: file, for: url, end: file.seekToEnd()).ranges
            .filter { $0.key.lowercased().hasSuffix(".nca") && !$0.value.isEmpty }
    }

    static func contentTable(in file: FileHandle, for url: URL, end: UInt64) throws -> ContainerTable {
        switch Format(url: url) {
        case .nsp: return try table(in: file, from: 0, through: end, format: .pfs)
        case .xci:
            var hasInitialData: Bool?
            let partitions = try cardPartitions(in: file, end: end, hasInitialData: &hasInitialData)
            guard let secure = partitions["secure"] else { throw Issue.missingSecurePartition }
            return try table(in: file, from: secure.lowerBound, through: secure.upperBound, format: .hfs)
        case nil: throw Issue.invalidHeader
        }
    }

    private static func cardPartitions(in file: FileHandle, end: UInt64, hasInitialData: inout Bool?) throws
        -> [String: Range<UInt64>] {
        let card = try Self.cardLayout(in: file, end: end)
        hasInitialData = card.headerOffset != 0
        return card.partitions.ranges
    }

    struct CardLayout {
        let headerOffset: UInt64
        let header: Data
        let partitionOffset: UInt64
        let partitions: ContainerTable
    }

    static func cardLayout(in file: FileHandle, end: UInt64, compressed: Bool = false) throws -> CardLayout {
        let cardHeaderSize: UInt64 = 0x200
        let initialDataSize: UInt64 = 0x1000
        var base: UInt64 = 0
        var cardHeader = try Self.read(file, at: base, length: cardHeaderSize, end: end)
        if Self.magic(cardHeader[0x100..<0x104]) != "HEAD", end >= initialDataSize + cardHeaderSize {
            base = initialDataSize
            cardHeader = try Self.read(file, at: base, length: cardHeaderSize, end: end)
        }
        guard Self.magic(cardHeader[0x100..<0x104]) == "HEAD" else { throw Issue.invalidHeader }
        var headerOffset = Self.littleEndian(cardHeader[0x130..<0x138])
        let headerLength = Self.littleEndian(cardHeader[0x138..<0x140])
        if compressed {
            // Upstream NSZ can retain the original HEAD fields while placing its new table at 0xF000.
            let offsetIsInBounds = headerOffset >= cardHeaderSize && headerOffset <= end - base - 4
            let hasRootSignature = try offsetIsInBounds &&
                Self.read(file, at: base + headerOffset, length: 4, end: end) == Data("HFS0".utf8)
            if !hasRootSignature {
                headerOffset = 0xf000
            }
        } else {
            guard headerOffset >= cardHeaderSize, headerLength >= 16 else { throw Issue.invalidFileTable }
            guard headerOffset <= end - base, headerLength <= end - base - headerOffset else { throw Issue.truncated }
        }
        let rootOffset = base + headerOffset
        let partitions = try Self.table(in: file, from: rootOffset, through: end, format: .hfs,
                                        declaredHeaderSize: compressed ? nil : headerLength,
                                        allowsTrimmedPartitions: compressed)
        return CardLayout(headerOffset: base, header: cardHeader, partitionOffset: rootOffset, partitions: partitions)
    }

    private static func secureEntries(in file: FileHandle, partitions: [String: Range<UInt64>]) throws
        -> [String: Range<UInt64>] {
        guard let secure = partitions["secure"] else { throw Issue.missingSecurePartition }
        return try Self.entries(in: file, from: secure.lowerBound, through: secure.upperBound, format: .hfs)
    }

    private static func archiveCount(in entries: [String: Range<UInt64>]) -> Int {
        entries.filter { $0.key.lowercased().hasSuffix(".nca") && !$0.value.isEmpty }.count
    }

    enum TableFormat {
        case pfs, hfs

        var signature: String { self == .pfs ? "PFS0" : "HFS0" }
        var entrySize: Int { self == .pfs ? 24 : 64 }
    }

    private static func entries(in file: FileHandle, from start: UInt64, through end: UInt64,
                                format: TableFormat, declaredHeaderSize: UInt64? = nil) throws -> [String: Range<UInt64>] {
        try table(in: file, from: start, through: end, format: format,
                  declaredHeaderSize: declaredHeaderSize).ranges
    }

    struct TableEntry {
        let name: String
        let range: Range<UInt64>
        let recordOffset: Int
        let nameOffset: Int
    }

    struct ContainerTable {
        let header: Data
        let entries: [TableEntry]

        var ranges: [String: Range<UInt64>] {
            Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0.range) })
        }
    }

    static func table(in file: FileHandle, from start: UInt64, through end: UInt64,
                      format: TableFormat, declaredHeaderSize: UInt64? = nil,
                      allowsTrimmedPartitions: Bool = false) throws -> ContainerTable {
        let header = try read(file, at: start, length: 16, end: end)
        guard magic(header.prefix(4)) == format.signature else {
            throw format == .pfs ? Issue.invalidHeader : Issue.invalidFileTable
        }
        let count = Int(littleEndian(header[4..<8]))
        let namesLength = Int(littleEndian(header[8..<12]))
        let entriesLength = count * format.entrySize
        let tableLength = entriesLength + namesLength
        guard UInt64(tableLength) <= end - start - 16 else { throw Issue.truncated }
        if let declaredHeaderSize, declaredHeaderSize != 16 + UInt64(tableLength) {
            throw Issue.invalidFileTable
        }
        guard count <= 65_535, namesLength <= 4 * 1024 * 1024 else { throw Issue.tableTooLarge }
        let table = try read(file, at: start + 16, length: UInt64(tableLength), end: end)
        let payloadStart = start + 16 + UInt64(tableLength)

        var entries: [TableEntry] = []
        var seen: Set<String> = []
        for index in 0..<count {
            let row = index * format.entrySize
            let offset = littleEndian(table[row..<(row + 8)])
            let length = littleEndian(table[(row + 8)..<(row + 16)])
            let nameOffset = Int(littleEndian(table[(row + 16)..<(row + 20)]))
            guard offset <= end - payloadStart else { throw Issue.truncated }
            guard nameOffset < namesLength else { throw Issue.invalidFileTable }
            let nameStart = entriesLength + nameOffset
            let nameLimit = min(nameStart + 1024, tableLength)
            guard let nameEnd = table[nameStart..<nameLimit].firstIndex(of: 0), nameEnd > nameStart,
                  let name = String(bytes: table[nameStart..<nameEnd], encoding: .utf8),
                  seen.insert(name).inserted else {
                throw Issue.invalidFileTable
            }
            let lower = payloadStart + offset
            let readableLength = end - lower
            if length > readableLength {
                // Permit only missing final sector padding in an XCZ root partition. Its inner file
                // table is still checked strictly against the actual bytes before any conversion.
                guard allowsTrimmedPartitions, ["secure", "normal", "update", "logo"].contains(name),
                      end <= UInt64.max - 0x1ff, length - readableLength == (0x200 - end % 0x200) % 0x200 else {
                    throw Issue.truncated
                }
            }
            entries.append(TableEntry(name: name, range: lower..<(lower + min(length, readableLength)),
                                      recordOffset: 16 + row, nameOffset: 16 + nameStart))
        }
        return ContainerTable(header: header + table, entries: entries)
    }

    private static func readTitleID(_ file: FileHandle, metadata: Range<UInt64>) throws -> String? {
        guard metadata.count >= 0x80 else { return nil }
        let meta = try read(file, at: metadata.lowerBound, length: 0x80, end: metadata.upperBound)
        let aciOffset = littleEndian(meta[0x70..<0x74])
        let aciSize = littleEndian(meta[0x74..<0x78])
        let metadataSize = metadata.upperBound - metadata.lowerBound
        guard aciOffset >= 0x80, aciOffset <= metadataSize, aciSize >= 0x40, aciSize <= metadataSize - aciOffset else {
            return nil
        }
        let aci = try read(file, at: metadata.lowerBound + aciOffset, length: 0x18, end: metadata.upperBound)
        guard magic(aci.prefix(4)) == "ACI0" else { return nil }
        let id = littleEndian(aci[0x10..<0x18])
        return id == 0 ? nil : String(format: "%016llX", id)
    }

    static func read(_ file: FileHandle, at offset: UInt64, length: UInt64, end: UInt64) throws -> Data {
        guard offset <= end, length <= end - offset else { throw Issue.truncated }
        guard length > 0 else { return Data() }
        try file.seek(toOffset: offset)
        guard let bytes = try file.read(upToCount: Int(length)), bytes.count == length else { throw Issue.truncated }
        return bytes
    }

    private static func magic(_ bytes: Data.SubSequence) -> String { String(decoding: bytes, as: UTF8.self) }

    static func littleEndian(_ bytes: Data.SubSequence) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

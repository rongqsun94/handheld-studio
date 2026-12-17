import CryptoKit
import Darwin
import Foundation

public struct ThreeDSApplicationArchive: Sendable {
    public typealias Issue = ThreeDSUpdateArchive.Issue

    public let url: URL
    public let titleID: UInt64
    public let version: UInt16
    public let programSize: UInt64
    public let programHash: String
    public let fingerprint: String
    public let mainRelativePath: String
    fileprivate let contents: [ThreeDSUpdateArchive.Content]

    /// Reads the CIA or ZCIA manifest and content headers. Extraction verifies the payload hashes.
    public static func inspect(_ url: URL) throws -> Self {
        guard ThreeDSFile.requiresInstallation(url) else { throw Issue.invalidArchive }
        return try ThreeDSUpdateArchive.withFile(url) { try ThreeDSUpdateArchive.readApplication($0, url: url) }
    }

    /// Writes the verified Azahar content folder to a new or empty caller-owned directory.
    public func extract(to directory: URL) throws {
        try ThreeDSUpdateArchive.extract(url, to: directory, fingerprint: fingerprint, contents: contents,
                                         resolve: ThreeDSUpdateArchive.readApplicationManifest)
    }
}

public struct ThreeDSUpdateArchive: Sendable {
    public enum Issue: LocalizedError, Equatable {
        case invalidArchive, invalidMetadata, notUpdate, notApplication, wrongTitle, encrypted
        case invalidContent, hashMismatch, changedSource, invalidDestination

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "无法读取这个 CIA 文件的结构。"
            case .invalidMetadata: "CIA 的内容清单缺失、损坏或校验失败。"
            case .notUpdate: "请选择 3DS 游戏更新 CIA。这个包的 Title ID 对应其他内容。"
            case .notApplication: "请选择 3DS 游戏本体或试玩版 CIA。这个包的 Title ID 对应其他内容。"
            case .wrongTitle: "CIA 的 Title ID 与其程序或所选 3DS 游戏不匹配。"
            case .encrypted: "请选择已完整解密的 3DS CIA。"
            case .invalidContent: "CIA 中缺少可用的程序，或内容范围无效。"
            case .hashMismatch: "CIA 内容的 SHA-256 校验失败。请检查备份文件。"
            case .changedSource: "CIA 文件在检查后发生变化。请重新选择。"
            case .invalidDestination: "无法写入 CIA 的暂存位置。请检查目录和目标文件。"
            }
        }
    }

    public let url: URL
    public let baseTitleID: UInt64
    public let updateTitleID: UInt64
    public let version: UInt16
    public let fingerprint: String
    private let manifest: Manifest
    private let contents: [Content]

    public static func baseTitleID(for game: URL) -> UInt64? {
        let token = game.startAccessingSecurityScopedResource()
        defer { if token { game.stopAccessingSecurityScopedResource() } }
        guard let result = ROMInspection.inspect(game), result.platform == .threeDS, result.header == .valid,
              let identity = result.identity, identity.kind == .titleId,
              let id = UInt64(identity.value, radix: 16), id >> 32 == 0x00040000 else { return nil }
        return id
    }

    public static func inspect(_ url: URL, baseTitleID: UInt64) throws -> Self {
        guard ThreeDSFile.requiresInstallation(url) else { throw Issue.invalidArchive }
        return try withFile(url) { try readArchive($0, url: url, baseTitleID: baseTitleID) }
    }

    public static func installedMetadata(_ url: URL, updateTitleID: UInt64) throws
        -> (version: UInt16, fingerprint: String, mainRelativePath: String, mainSize: UInt64) {
        try withFile(url) { file in
            let manifest = try readManifest(from: file, at: 0, size: file.size)
            guard manifest.titleID == updateTitleID else { throw Issue.wrongTitle }
            guard let main = manifest.records.first else { throw Issue.invalidContent }
            return (manifest.version, manifest.fingerprint, manifest.relativePath(for: main), main.size)
        }
    }

    /// Extracts the native content folder from a local CIA. The caller publishes this staging folder after success.
    public func extract(to directory: URL) throws {
        try Self.extract(url, to: directory, fingerprint: fingerprint, contents: contents) { file in
            let valid = try Self.readArchive(file, url: url, baseTitleID: baseTitleID)
            return (valid.manifest, valid.contents)
        }
    }

    fileprivate static func extract(_ url: URL, to directory: URL, fingerprint: String, contents: [Content],
                                    resolve: (ThreeDSImage) throws -> (Manifest, [Content])) throws {
        guard directory.isFileURL else { throw Issue.invalidDestination }
        let files = FileManager.default
        var created: [URL] = []
        var finished = false
        defer {
            if !finished {
                for path in created.reversed() { try? files.removeItem(at: path) }
            }
        }
        try withFile(url) { input in
            let (manifest, verifiedContents) = try resolve(input)
            guard manifest.fingerprint == fingerprint, verifiedContents == contents else { throw Issue.changedSource }

            let existingType: FileAttributeType?
            do { existingType = try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                existingType = nil
            }
            if let existingType {
                guard existingType == .typeDirectory,
                      try files.contentsOfDirectory(atPath: directory.path).isEmpty else {
                    throw Issue.invalidDestination
                }
            } else {
                try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
                created.append(directory)
            }

            let contentDirectory: URL
            // Azahar looks in this subdirectory when the second content chunk is marked optional.
            if manifest.usesContentSubfolder {
                contentDirectory = directory.appending(path: "00000000", directoryHint: .isDirectory)
                try files.createDirectory(at: contentDirectory, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
                created.append(contentDirectory)
            } else {
                contentDirectory = directory
            }
            for content in verifiedContents {
                let name = String(format: "%08x.app", content.record.id)
                let path = contentDirectory.appending(path: name)
                let out = try openOutput(path)
                created.append(path)
                defer { try? out.close() }
                try copy(content, from: input, to: out)
                try out.close()
            }
            let path = directory.appending(path: "00000000.tmd")
            let out = try openOutput(path)
            created.append(path)
            defer { try? out.close() }
            try out.write(contentsOf: manifest.bytes)
            try out.close()
        }
        finished = true
    }

    fileprivate struct Record: Equatable, Sendable {
        let id: UInt32
        let index: UInt16
        let flags: UInt16
        let size: UInt64
        let hash: Data
    }

    fileprivate struct Manifest: Sendable {
        let bytes: Data
        let titleID: UInt64
        let version: UInt16
        let records: [Record]

        var fingerprint: String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }

        var usesContentSubfolder: Bool { records.count > 1 && records[1].flags & 0x4000 != 0 }

        func relativePath(for record: Record) -> String {
            let name = String(format: "%08x.app", record.id)
            return usesContentSubfolder ? "00000000/\(name)" : name
        }
    }

    fileprivate struct Content: Equatable, Sendable {
        let record: Record
        let offset: UInt64
    }

    private struct ArchiveLayout {
        let present: Data
        let ticket: UInt64
        let ticketSize: UInt64
        let tmd: UInt64
        let tmdSize: UInt64
        let contentStart: UInt64
        let contentEnd: UInt64

        func contains(_ index: UInt16) -> Bool {
            let index = Int(index)
            return present[0x20 + index / 8] & (0x80 >> (index % 8)) != 0
        }

        var presentCount: Int { present.reduce(0) { $0 + $1.nonzeroBitCount } }
    }

    private static func archiveLayout(_ file: ThreeDSImage) throws -> ArchiveLayout {
        let end = file.size
        let header = try read(file, at: 0, length: 0x2020, end: end, issue: .invalidArchive)
        let headerSize = little(header[0..<4])
        guard headerSize >= 0x2020 else { throw Issue.invalidArchive }
        let cert = align(headerSize)
        let ticket = align(cert + little(header[8..<12]))
        let ticketSize = little(header[12..<16])
        let tmd = align(ticket + ticketSize)
        let tmdSize = little(header[16..<20])
        let contentStart = align(tmd + tmdSize)
        let contentSize = little(header[24..<32])
        guard contentStart <= end, contentSize > 0, contentSize <= end - contentStart else {
            throw Issue.invalidArchive
        }
        let contentEnd = contentStart + contentSize
        let metaSize = little(header[20..<24])
        if metaSize > 0 {
            guard contentEnd <= UInt64.max - 0x3F else { throw Issue.invalidArchive }
            let meta = align(contentEnd)
            guard meta <= end, metaSize <= end - meta else { throw Issue.invalidArchive }
        }
        return ArchiveLayout(present: header[0x20..<0x2020], ticket: ticket, ticketSize: ticketSize,
                             tmd: tmd, tmdSize: tmdSize, contentStart: contentStart, contentEnd: contentEnd)
    }

    static func packageMetadata(_ file: ThreeDSImage) throws -> (titleID: UInt64, version: UInt16, hasEncryptedContent: Bool) {
        let layout = try archiveLayout(file)
        let manifest = try readManifest(from: file, at: layout.tmd, size: layout.tmdSize, requiresMain: false)
        guard manifest.titleID != 0 else { throw Issue.invalidMetadata }
        try checkTicket(file, start: layout.ticket, size: layout.ticketSize, titleID: manifest.titleID)

        var presentCount = 0
        var encrypted = false
        var offset = layout.contentStart
        for record in manifest.records where layout.contains(record.index) {
            guard record.size > 0, record.size <= layout.contentEnd - offset else { throw Issue.invalidContent }
            if record.flags & 1 != 0 {
                encrypted = true
            } else if record.index == 0, record.size >= 0x200 {
                // A plaintext CIA content record can still wrap an encrypted NCCH image.
                let header = try read(file, at: offset, length: 0x200, end: layout.contentEnd, issue: .invalidContent)
                if header[0x100..<0x104].elementsEqual("NCCH".utf8), header[0x18F] & 4 == 0 {
                    encrypted = true
                }
            }
            presentCount += 1
            offset += record.size
        }
        guard presentCount == layout.presentCount, offset == layout.contentEnd else { throw Issue.invalidContent }
        if [0x00040000, 0x00040002, 0x0004000E].contains(manifest.titleID >> 32), !layout.contains(0) {
            throw Issue.invalidContent
        }
        return (manifest.titleID, manifest.version, encrypted)
    }

    private static func readArchive(_ file: ThreeDSImage, url: URL, baseTitleID: UInt64) throws -> Self {
        guard baseTitleID >> 32 == 0x00040000 else { throw Issue.wrongTitle }
        let layout = try archiveLayout(file)
        let manifest = try readManifest(from: file, at: layout.tmd, size: layout.tmdSize)
        guard manifest.titleID >> 32 == 0x0004000E else { throw Issue.notUpdate }
        guard baseTitleID & 0xffff_ffff == manifest.titleID & 0xffff_ffff else { throw Issue.wrongTitle }
        try checkTicket(file, start: layout.ticket, size: layout.ticketSize, titleID: manifest.titleID)
        let contents = try nativeContents(file, layout: layout, manifest: manifest,
                                          programIDs: [baseTitleID, manifest.titleID])
        return Self(url: url, baseTitleID: baseTitleID, updateTitleID: manifest.titleID, version: manifest.version,
                    fingerprint: manifest.fingerprint, manifest: manifest, contents: contents)
    }

    fileprivate static func readApplication(_ file: ThreeDSImage, url: URL) throws -> ThreeDSApplicationArchive {
        let (manifest, contents) = try readApplicationManifest(file)
        guard let main = contents.first else { throw Issue.invalidContent }
        return ThreeDSApplicationArchive(url: url, titleID: manifest.titleID, version: manifest.version,
                                         programSize: main.record.size,
                                         programHash: main.record.hash.map { String(format: "%02x", $0) }.joined(),
                                         fingerprint: manifest.fingerprint,
                                         mainRelativePath: manifest.relativePath(for: main.record), contents: contents)
    }

    fileprivate static func readApplicationManifest(_ file: ThreeDSImage) throws -> (Manifest, [Content]) {
        let layout = try archiveLayout(file)
        let manifest = try readManifest(from: file, at: layout.tmd, size: layout.tmdSize)
        let family = manifest.titleID >> 32
        guard family == 0x00040000 || family == 0x00040002 else { throw Issue.notApplication }
        try checkTicket(file, start: layout.ticket, size: layout.ticketSize, titleID: manifest.titleID)
        let contents = try nativeContents(file, layout: layout, manifest: manifest,
                                          programIDs: [manifest.titleID], application: true)
        return (manifest, contents)
    }

    private static func nativeContents(_ file: ThreeDSImage, layout: ArchiveLayout, manifest: Manifest,
                                       programIDs: Set<UInt64>, application: Bool = false) throws -> [Content] {
        var contents: [Content] = []
        var offset = layout.contentStart
        for record in manifest.records {
            if !layout.contains(record.index) {
                guard record.index != 0, record.flags & 0x4000 != 0 else { throw Issue.invalidContent }
                continue
            }
            guard record.flags & 1 == 0 else { throw Issue.encrypted }
            guard record.size >= 0x200, record.size <= layout.contentEnd - offset else { throw Issue.invalidContent }
            let ncch = try read(file, at: offset, length: 0x200, end: layout.contentEnd, issue: .invalidContent)
            try checkNCCH(ncch, record: record, file: file, offset: offset, programIDs: programIDs)
            if application, record.index != 0 {
                // An electronic manual or DLP archive is a CFA sharing the program ID.
                guard ncch[0x18D] & 2 == 0 else { throw Issue.invalidContent }
                guard programIDs.contains(little(ncch[0x118..<0x120])) else { throw Issue.wrongTitle }
            }
            contents.append(Content(record: record, offset: offset))
            offset += record.size
        }
        guard contents.count == layout.presentCount, contents.first?.record.index == 0, offset == layout.contentEnd else {
            throw Issue.invalidContent
        }
        return contents
    }

    private static func readManifest(from file: ThreeDSImage, at offset: UInt64, size: UInt64,
                                     requiresMain: Bool = true) throws -> Manifest {
        // The format uses at most 65,535 fixed-size content records.
        guard size <= 4 * 1024 * 1024 else { throw Issue.invalidMetadata }
        let data = try read(file, at: offset, length: size, end: file.size, issue: .invalidMetadata)
        let body = try signatureBody(data)
        let recordsStart = body + 0x9C4
        guard data.count >= recordsStart else { throw Issue.invalidMetadata }
        let version = UInt16(big(data[(body + 0x9C)..<(body + 0x9E)]))
        let recordCount = Int(big(data[(body + 0x9E)..<(body + 0xA0)]))
        guard recordCount > 0, recordCount <= (data.count - recordsStart) / 0x30 else {
            throw Issue.invalidMetadata
        }

        let info = body + 0xC4
        let infoHash = data[(body + 0xA4)..<info]
        guard SHA256.hash(data: data[info..<recordsStart]).elementsEqual(infoHash) else { throw Issue.invalidMetadata }
        var checked = 0
        for start in stride(from: info, to: recordsStart, by: 0x24) {
            let first = Int(big(data[start..<(start + 2)]))
            let count = Int(big(data[(start + 2)..<(start + 4)]))
            if count == 0 { break }
            guard first == checked, count <= recordCount - first else { throw Issue.invalidMetadata }
            let lower = recordsStart + first * 0x30
            let upper = lower + count * 0x30
            guard SHA256.hash(data: data[lower..<upper]).elementsEqual(data[(start + 4)..<(start + 0x24)]) else {
                throw Issue.invalidMetadata
            }
            checked += count
        }
        guard checked == recordCount else { throw Issue.invalidMetadata }

        var ids: Set<UInt32> = []
        var indices: Set<UInt16> = []
        let records = try stride(from: recordsStart, to: recordsStart + recordCount * 0x30, by: 0x30).map { start in
            let id = UInt32(big(data[start..<(start + 4)]))
            let index = UInt16(big(data[(start + 4)..<(start + 6)]))
            guard ids.insert(id).inserted, indices.insert(index).inserted else { throw Issue.invalidMetadata }
            return Record(id: id, index: index, flags: UInt16(big(data[(start + 6)..<(start + 8)])),
                          size: big(data[(start + 8)..<(start + 16)]), hash: Data(data[(start + 16)..<(start + 48)]))
        }
        guard !requiresMain || records.first?.index == 0 else { throw Issue.invalidMetadata }
        return Manifest(bytes: data, titleID: big(data[(body + 0x4C)..<(body + 0x54)]),
                        version: version, records: records)
    }

    private static func checkTicket(_ file: ThreeDSImage, start: UInt64, size: UInt64, titleID: UInt64) throws {
        let data = try read(file, at: start, length: min(size, 0x400), end: file.size, issue: .invalidMetadata)
        let body = try signatureBody(data)
        guard data.count >= body + 0xA4 else { throw Issue.invalidMetadata }
        guard big(data[(body + 0x9C)..<(body + 0xA4)]) == titleID else { throw Issue.wrongTitle }
    }

    private static func checkNCCH(_ data: Data, record: Record, file: ThreeDSImage, offset: UInt64,
                                  programIDs: Set<UInt64>) throws {
        guard data[0x100..<0x104].elementsEqual("NCCH".utf8), data[0x18E] <= 22 else { throw Issue.invalidContent }
        let mediaUnit = UInt64(0x200) << data[0x18E]
        let declaredSize = little(data[0x104..<0x108]) * mediaUnit
        guard declaredSize >= 0x200, declaredSize <= record.size else { throw Issue.invalidContent }
        guard data[0x18F] & 4 != 0 else { throw Issue.encrypted }
        if record.index == 0 {
            let titleID = little(data[0x118..<0x120])
            guard programIDs.contains(titleID) else { throw Issue.wrongTitle }
            let exeOffset = little(data[0x1A0..<0x1A4]) * mediaUnit
            let exeSize = little(data[0x1A4..<0x1A8]) * mediaUnit
            guard data[0x18D] & 2 != 0, exeOffset >= 0x200, exeSize >= 0x200,
                  exeOffset <= declaredSize, exeSize <= declaredSize - exeOffset else { throw Issue.invalidContent }
            let exefs = try read(file, at: offset + exeOffset, length: 0x200,
                                 end: offset + declaredSize, issue: .invalidContent)
            // Azahar switches to the installed NCCH for execution. It needs a valid .code section there.
            let code = stride(from: 0, to: 0x80, by: 0x10).first { entry in
                exefs[entry..<(entry + 8)].prefix(while: { $0 != 0 }).elementsEqual(".code".utf8)
            }
            guard let code else { throw Issue.invalidContent }
            let codeOffset = little(exefs[(code + 8)..<(code + 12)])
            let codeSize = little(exefs[(code + 12)..<(code + 16)])
            let payload = exeSize - 0x200
            guard codeSize > 0, codeOffset <= payload, codeSize <= payload - codeOffset else {
                throw Issue.invalidContent
            }
        }
    }

    private static func signatureBody(_ data: Data) throws -> Int {
        guard data.count >= 4 else { throw Issue.invalidMetadata }
        switch big(data[0..<4]) {
        case 0x10000, 0x10003: return 0x240
        case 0x10001, 0x10004: return 0x140
        case 0x10002, 0x10005: return 0x40
        default: throw Issue.invalidMetadata
        }
    }

    fileprivate static func withFile<T>(_ url: URL, _ read: (ThreeDSImage) throws -> T) throws -> T {
        do { return try ThreeDSImage.withFile(url, read) }
        catch is ThreeDSGameInspection.Issue { throw Issue.invalidArchive }
    }

    private static func openOutput(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func copy(_ content: Content, from input: ThreeDSImage, to output: FileHandle) throws {
        var hash = SHA256()
        let end = content.offset + content.record.size
        var position = content.offset
        while position < end {
            try Task.checkCancellation()
            let length = min(end - position, 1_048_576)
            let data = try read(input, at: position, length: length, end: end, issue: .invalidContent)
            hash.update(data: data)
            try output.write(contentsOf: data)
            position += length
        }
        guard hash.finalize().elementsEqual(content.record.hash) else { throw Issue.hashMismatch }
    }

    private static func read(_ file: ThreeDSImage, at offset: UInt64, length: UInt64,
                             end: UInt64, issue: Issue) throws -> Data {
        guard offset <= end, length <= end - offset else { throw issue }
        do { return try file.read(at: offset, length: length) }
        catch is ThreeDSGameInspection.Issue { throw issue }
    }

    private static func align(_ size: UInt64) -> UInt64 { (size + 0x3F) & ~0x3F }
    private static func little(_ bytes: Data) -> UInt64 { bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) } }
    private static func big(_ bytes: Data) -> UInt64 { bytes.reduce(0) { ($0 << 8) | UInt64($1) } }
}

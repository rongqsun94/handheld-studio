import CryptoKit
import Darwin
import Foundation
import ROMArchiveBridge
import ROMCatalog

enum ROMArchiveImport {
    enum ArchiveKind {
        case zip, switchCompressed, switchSplit
    }

    enum Issue: Error {
        case archive(kind: ArchiveKind, filename: String, underlying: any Error)
        case invalidCompressedFilename
        case invalidExpandedSwitchArchive
        case insufficientSplitStorage(String)
        case invalidSplitFilename
        case invalidAssembledSwitchArchive
        case splitPartChanged(String)
        case nonLocalZIP
        case invalidZIPFileType
        case unreadableZIP(detail: String?)
        case encryptedZIPEntry(String)
        case invalidZIPEntrySize(String)
        case insufficientZIPStorage(String)
        case unrecognizedZIPEntry(String)
        case noSupportedZIPEntries
        case oversizedZIPEntry
        case incompleteZIPEntry
        case changedLocalCopy
        case invalidImportDirectory
    }

    private static let chunkSize = 1024 * 1024

    private struct GameCopy {
        let stagingDirectory: URL
        let name: String
        let key: String
        let size: UInt64
        let digest: SHA256.Digest
    }

    static func prepare(_ urls: [URL], in directory: URL) throws -> [URL] {
        var games: [URL] = []
        var splitInputs: Set<URL> = []
        for url in urls {
            try Task.checkCancellation()
            let isZIP = url.pathExtension.lowercased() == "zip"
            let expandedExtension = expandedSwitchExtension(url)
            do {
                if isZIP {
                    games += try extract(url, in: directory)
                } else if let suffix = expandedExtension {
                    games.append(try unpackSwitch(url, as: suffix, in: directory) { _ in }.archive)
                } else if let backup = try SwitchSplitBackup.resolve(url) {
                    if splitInputs.insert(backup.identifier).inserted {
                        games.append(try assemble(backup, in: directory))
                    }
                } else {
                    games.append(url)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let kind: ArchiveKind
                if isZIP { kind = .zip }
                else if expandedExtension != nil { kind = .switchCompressed }
                else { kind = .switchSplit }
                throw Issue.archive(kind: kind, filename: url.lastPathComponent, underlying: error)
            }
        }
        return games
    }

    private static func expandedSwitchExtension(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "nsz": "nsp"
        case "xcz": "xci"
        default: nil
        }
    }

    // The content inspector receives the staged NSP or XCI. A rejection leaves neither
    // a durable copy nor a library entry.
    static func prepareSwitchAddOn<Contents>(_ source: URL, in directory: URL,
                                              inspect: (URL, Bool) throws -> Contents) throws
        -> (archive: URL, contents: Contents) {
        try Task.checkCancellation()
        if let suffix = expandedSwitchExtension(source) {
            return try unpackSwitch(source, as: suffix, in: directory) { try inspect($0, true) }
        }
        let contents = try inspect(source, false)
        try Task.checkCancellation()
        return (source.standardizedFileURL.resolvingSymlinksInPath(), contents)
    }

    private static func unpackSwitch<Contents>(_ source: URL, as suffix: String, in directory: URL,
                                               inspect: (URL) throws -> Contents) throws
        -> (archive: URL, contents: Contents) {
        let (root, staging) = try createStagingDirectory(in: directory)
        defer { try? FileManager.default.removeItem(at: staging) }
        let candidate = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let copy = try expandSwitch(source, as: suffix, in: candidate)
        try Task.checkCancellation()
        let contents = try inspect(candidate.appendingPathComponent(copy.name))
        try Task.checkCancellation()
        return (try publish(copy, in: root), contents)
    }

    private static func expandSwitch(_ source: URL, as suffix: String, in candidate: URL) throws -> GameCopy {
        let stem = source.deletingPathExtension().lastPathComponent
        guard let name = filename(for: "\(stem).\(suffix)") else {
            throw Issue.invalidCompressedFilename
        }
        let output = candidate.appendingPathComponent(name)
        let available = try? candidate.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        let maximumOutputSize = available.flatMap(UInt64.init(exactly:))
        let size = try SwitchCompressedArchive.expand(source, to: output, maximumOutputSize: maximumOutputSize)
        guard let inspection = SwitchContainerInspection.inspect(output), inspection.issue == nil,
              let hash = try digest(of: output, size: size) else {
            throw Issue.invalidExpandedSwitchArchive
        }
        return GameCopy(stagingDirectory: candidate, name: name,
                        key: storageKey(platform: .switchConsole, file: output, digest: hash),
                        size: size, digest: hash)
    }

    private static func assemble(_ backup: SwitchSplitBackup, in directory: URL) throws -> URL {
        let (root, staging) = try createStagingDirectory(in: directory)
        defer { try? FileManager.default.removeItem(at: staging) }
        if let available = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           available >= 0, backup.totalSize > UInt64(available) {
            throw Issue.insufficientSplitStorage(backup.filename)
        }
        guard let name = filename(for: backup.filename) else {
            throw Issue.invalidSplitFilename
        }
        let candidate = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let file = candidate.appendingPathComponent(name)
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw fileError() }
        let writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? writer.close() }
        var hash = SHA256()
        for part in backup.parts {
            try copyPart(part.url, bytes: part.size, to: writer, hash: &hash)
        }
        try writer.close()
        guard let inspection = SwitchContainerInspection.inspect(file), inspection.issue == nil else {
            throw Issue.invalidAssembledSwitchArchive
        }
        try Task.checkCancellation()
        let digest = hash.finalize()
        let copy = GameCopy(stagingDirectory: candidate, name: name,
                            key: storageKey(platform: .switchConsole, file: file, digest: digest),
                            size: backup.totalSize, digest: digest)
        return try publish(copy, in: root)
    }

    private static func copyPart(_ part: URL, bytes: UInt64, to writer: FileHandle, hash: inout SHA256) throws {
        try Task.checkCancellation()
        let descriptor = open(part.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw fileError() }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        let changed = Issue.splitPartChanged(part.lastPathComponent)
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size > 0, UInt64(before.st_size) == bytes else { throw changed }
        var remaining = bytes
        while remaining > 0 {
            try Task.checkCancellation()
            let count = try autoreleasepool {
                guard let chunk = try reader.read(upToCount: Int(min(remaining, UInt64(chunkSize)))), !chunk.isEmpty else {
                    throw changed
                }
                try writer.write(contentsOf: chunk)
                hash.update(data: chunk)
                return UInt64(chunk.count)
            }
            remaining -= count
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { throw changed }
    }

    private static func extract(_ archive: URL, in directory: URL) throws -> [URL] {
        guard archive.isFileURL, directory.isFileURL else {
            throw Issue.nonLocalZIP
        }
        let accessed = archive.startAccessingSecurityScopedResource()
        defer { if accessed { archive.stopAccessingSecurityScopedResource() } }
        let input = archive.resolvingSymlinksInPath().standardizedFileURL
        let descriptor = open(input.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw fileError() }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
            throw Issue.invalidZIPFileType
        }

        let errorCapacity = 1024
        var errorText = [CChar](repeating: 0, count: errorCapacity)
        guard let reader = hs_zip_open(descriptor, &errorText, errorCapacity) else {
            throw zipError(String(cString: errorText))
        }
        defer { hs_zip_close(reader) }

        let (root, staging) = try createStagingDirectory(in: directory)
        defer { try? FileManager.default.removeItem(at: staging) }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 16)
        defer { buffer.deallocate() }
        var stagedGames: [GameCopy] = []
        var keys: Set<String> = []
        var entry = HSZipEntry()
        while true {
            try Task.checkCancellation()
            let status = hs_zip_next(reader, &entry)
            if status == 0 { break }
            guard status == 1 else { throw zipError(String(cString: hs_zip_error(reader))) }
            guard entry.is_regular, let path = entry.name.flatMap(String.init(validatingCString:)),
                  let name = filename(for: path) else {
                guard hs_zip_skip(reader) == 0 else { throw zipError(String(cString: hs_zip_error(reader))) }
                continue
            }
            let typeURL = staging.appendingPathComponent(name)
            let expandedSuffix = expandedSwitchExtension(typeURL)
            guard Platform.detect(typeURL) != nil || expandedSuffix != nil else {
                guard hs_zip_skip(reader) == 0 else { throw zipError(String(cString: hs_zip_error(reader))) }
                continue
            }
            guard !entry.is_encrypted else {
                throw Issue.encryptedZIPEntry(name)
            }
            guard entry.size > 0 else {
                throw Issue.invalidZIPEntrySize(name)
            }
            if let available = try? staging.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               entry.size > available {
                throw Issue.insufficientZIPStorage(name)
            }

            let candidate = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let file = candidate.appendingPathComponent(name)
            let digest = try writeMember(reader, to: file, size: UInt64(entry.size), buffer: buffer)
            if ThreeDSFile.requiresInstallation(file),
               ThreeDSGameInspection.inspect(file)?.status != .installableApplication {
                try FileManager.default.removeItem(at: candidate)
                continue
            }
            let copy: GameCopy
            if let expandedSuffix {
                copy = try expandSwitch(file, as: expandedSuffix, in: candidate)
                try FileManager.default.removeItem(at: file)
            } else {
                guard let platform = Platform.detect(file) else {
                    throw Issue.unrecognizedZIPEntry(name)
                }
                copy = GameCopy(stagingDirectory: candidate, name: name,
                                key: storageKey(platform: platform, file: file, digest: digest),
                                size: UInt64(entry.size), digest: digest)
            }
            if keys.insert(copy.key).inserted {
                stagedGames.append(copy)
            } else {
                try FileManager.default.removeItem(at: candidate)
            }
        }
        guard !stagedGames.isEmpty else {
            throw Issue.noSupportedZIPEntries
        }
        try Task.checkCancellation()
        // A verified member directory is published atomically. Other processes may reuse
        // that copy as soon as it exists, even if their own archive has a different name.
        return try stagedGames.map { try publish($0, in: root) }
    }

    private static func createStagingDirectory(in directory: URL) throws -> (root: URL, staging: URL) {
        let root = directory.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try requireDirectory(root)
        let staging = root.appendingPathComponent(".import-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return (root, staging)
    }

    private static func storageKey(platform: Platform, file: URL, digest: SHA256.Digest) -> String {
        // Keep meaningful format extensions distinct even when two entries have identical bytes.
        "\(platform.rawValue)-\(digest.map { String(format: "%02x", $0) }.joined())-\(file.pathExtension)"
    }

    private static func filename(for path: String) -> String? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, let last = parts.last, !first.isEmpty, !last.hasPrefix("."),
              !(first.count >= 2 && first.dropFirst().first == ":"),
              !parts.contains(where: { $0 == ".." || $0 == "__MACOSX" }) else { return nil }
        let original = String(last) as NSString
        let suffix = original.pathExtension.lowercased()
        guard !suffix.isEmpty,
              suffix.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else { return nil }
        let stem = original.deletingPathExtension
        var safeStem = ""
        var length = 0
        for character in stem {
            let originalCharacter = String(character)
            let safe = originalCharacter.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || $0 == ":"
            }) ? "_" : originalCharacter
            let bytes = safe.decomposedStringWithCanonicalMapping.utf8.count
            guard length + bytes <= 180 else { break }
            safeStem += safe
            length += bytes
        }
        safeStem = safeStem.trimmingCharacters(in: .whitespacesAndNewlines)
        if safeStem.isEmpty || safeStem.hasPrefix(".") { safeStem = "游戏" }
        return "\(safeStem.precomposedStringWithCanonicalMapping).\(suffix)"
    }

    private static func writeMember(_ reader: OpaquePointer, to file: URL, size: UInt64,
                                    buffer: UnsafeMutableRawPointer) throws -> SHA256.Digest {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw fileError() }
        let writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var hash = SHA256()
        var written: UInt64 = 0
        while true {
            try Task.checkCancellation()
            let count = hs_zip_read(reader, buffer, chunkSize)
            guard count >= 0 else { throw zipError(String(cString: hs_zip_error(reader))) }
            if count == 0 { break }
            guard count <= chunkSize, UInt64(count) <= size - written else {
                throw Issue.oversizedZIPEntry
            }
            let bytes = Data(bytesNoCopy: buffer, count: Int(count), deallocator: .none)
            try writer.write(contentsOf: bytes)
            hash.update(data: bytes)
            written += UInt64(count)
        }
        try writer.close()
        guard written == size else {
            throw Issue.incompleteZIPEntry
        }
        return hash.finalize()
    }

    private static func publish(_ copy: GameCopy, in root: URL) throws -> URL {
        let destination = root.appendingPathComponent(copy.key, isDirectory: true)
        if renamex_np(copy.stagingDirectory.path, destination.path, UInt32(RENAME_EXCL)) == 0 {
            return destination.appendingPathComponent(copy.name).resolvingSymlinksInPath()
        }
        guard errno == EEXIST else { throw fileError() }
        try requireDirectory(destination)
        let entries = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])
        guard entries.count == 1, let existing = entries.first,
              existing.pathExtension == (copy.name as NSString).pathExtension,
              try digest(of: existing, size: copy.size) == copy.digest else {
            throw Issue.changedLocalCopy
        }
        return existing.resolvingSymlinksInPath()
    }

    private static func digest(of file: URL, size: UInt64) throws -> SHA256.Digest? {
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size >= 0, UInt64(metadata.st_size) == size else { return nil }
        var hash = SHA256()
        var read: UInt64 = 0
        while read < size {
            try Task.checkCancellation()
            let count = try autoreleasepool { () throws -> UInt64? in
                guard let data = try reader.read(upToCount: chunkSize), !data.isEmpty,
                      UInt64(data.count) <= size - read else { return nil }
                hash.update(data: data)
                return UInt64(data.count)
            }
            guard let count else { return nil }
            read += count
        }
        guard try reader.read(upToCount: 1)?.isEmpty != false else { return nil }
        return hash.finalize()
    }

    private static func requireDirectory(_ directory: URL) throws {
        var metadata = stat()
        guard lstat(directory.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR else {
            throw Issue.invalidImportDirectory
        }
    }

    private static func fileError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func zipError(_ detail: String) -> Issue {
        .unreadableZIP(detail: detail.isEmpty ? nil : String(detail.prefix(240)))
    }
}

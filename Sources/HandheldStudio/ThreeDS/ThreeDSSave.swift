import Darwin
import Foundation
import ROMCatalog

struct ThreeDSSave: Sendable {
    private static let zeroID = String(repeating: "0", count: 32)
    private static let archiveName = "00000001"
    private static let metadataName = "00000001.metadata"
    let titleID: String

    init?(game: Game) {
        if let installed = game.threeDSInstalledApplication {
            titleID = String(format: "%016llx", installed.titleID)
            return
        }
        let accessed = game.url.startAccessingSecurityScopedResource()
        defer { if accessed { game.url.stopAccessingSecurityScopedResource() } }
        guard game.platform == .threeDS, let info = ROMInspection.inspect(game.url), info.header == .valid,
              let identity = info.identity, identity.kind == .titleId, identity.value.count == 16,
              ["00040000", "00040002", "00040010"].contains(String(identity.value.prefix(8))) else { return nil }
        titleID = identity.value.lowercased()
    }

    private var components: [String] {
        ["Nintendo 3DS", Self.zeroID, Self.zeroID, "title",
         String(titleID.prefix(8)), String(titleID.suffix(8)), "data"]
    }

    func archiveDirectory(on sdCard: URL) -> URL {
        sdCard.appending(path: components.joined(separator: "/") + "/" + Self.archiveName,
                         directoryHint: .isDirectory)
    }

    func otherBuiltInCards(for game: Game, paths: StudioPaths) -> [URL] {
        let root = paths.gameSavesDirectory.resolvingSymlinksInPath().standardizedFileURL
        let entries = try? FileManager.default.contentsOfDirectory(at: root,
                                                                   includingPropertiesForKeys: nil)
        return (entries ?? []).compactMap { entry in
            guard let id = UUID(uuidString: entry.lastPathComponent), id != game.id,
                  (try? itemType(entry)) == .typeDirectory else { return nil }
            let azahar = entry.appending(path: "Azahar", directoryHint: .isDirectory)
            let card = azahar.appending(path: "sdmc", directoryHint: .isDirectory)
            guard (try? itemType(azahar)) == .typeDirectory, (try? itemType(card)) == .typeDirectory,
                  let data = try? dataDirectory(on: card),
                  (try? validateContents(of: data.appending(path: Self.archiveName))) == true else { return nil }
            return card
        }.sorted { $0.path < $1.path }
    }

    func backupCards(in directory: URL) -> [URL] {
        guard (try? itemType(directory)) == .typeDirectory,
              let entries = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                         includingPropertiesForKeys: nil) else { return [] }
        return entries.filter { card in
            guard card.lastPathComponent.hasPrefix("\(titleID)-"), (try? itemType(card)) == .typeDirectory,
                  let data = try? dataDirectory(on: card) else { return false }
            return (try? validateContents(of: data.appending(path: Self.archiveName))) == true
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    @discardableResult
    func copy(from sourceCard: URL, to destinationCard: URL, backups: URL, savesDirectory: URL) throws -> URL? {
        let manager = FileManager.default
        let games = savesDirectory.resolvingSymlinksInPath().standardizedFileURL
        let roots = Set([sourceCard, destinationCard].flatMap { card in
            [card.standardizedFileURL, card.resolvingSymlinksInPath().standardizedFileURL].compactMap { path -> URL? in
                let azahar = path.deletingLastPathComponent()
                let game = azahar.deletingLastPathComponent()
                guard path.lastPathComponent == "sdmc", azahar.lastPathComponent == "Azahar",
                      UUID(uuidString: game.lastPathComponent) != nil,
                      game.deletingLastPathComponent().resolvingSymlinksInPath().path == games.path else { return nil }
                return game.resolvingSymlinksInPath().standardizedFileURL
            }
        })
        let soloAccess = try roots.sorted { $0.path < $1.path }.map { game in
            try manager.createDirectory(at: game, withIntermediateDirectories: true)
            return try SaveProfileAccess(game)
        }
        defer { withExtendedLifetime(soloAccess) {} }

        let source = try dataDirectory(on: sourceCard)
        let destination = try dataDirectory(on: destinationCard)
        guard source.path != destination.path, try !sameDirectory(source, destination) else {
            throw StudioError("来源和目标使用同一份 3DS 存档。")
        }
        let payload = source.appending(path: Self.archiveName, directoryHint: .isDirectory)
        let metadata = source.appending(path: Self.metadataName)
        guard try itemType(payload) == .typeDirectory, try validateContents(of: payload) else {
            throw StudioError("来源目录里还没有这款游戏的存档。请先在游戏内保存。")
        }
        let hasMetadata = try hasFormatMetadata(at: metadata)
        if !hasMetadata, try !hasFormatMetadata(at: destination.appending(path: Self.metadataName)) {
            throw StudioError("来源缺少 Azahar 格式资料。请先在目标打开此游戏并创建游戏内存档。")
        }

        let parent = destination.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appending(path: ".studio-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: stage) }

        let existing = try itemType(destination) != nil
        if existing {
            _ = try validateContents(of: destination)
            try manager.copyItem(at: destination, to: stage)
            let replaced = hasMetadata ? [Self.archiveName, Self.metadataName] : [Self.archiveName]
            for name in replaced {
                let old = stage.appending(path: name)
                if try itemType(old) != nil { try manager.removeItem(at: old) }
            }
        } else {
            try manager.createDirectory(at: stage, withIntermediateDirectories: false)
        }
        try manager.copyItem(at: payload, to: stage.appending(path: Self.archiveName, directoryHint: .isDirectory))
        if hasMetadata { try manager.copyItem(at: metadata, to: stage.appending(path: Self.metadataName)) }

        var backup: URL?
        let previousPayload = destination.appending(path: Self.archiveName)
        if try itemType(previousPayload) == .typeDirectory, try validateContents(of: previousPayload) {
            try manager.createDirectory(at: backups, withIntermediateDirectories: true)
            let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
            let folder = backups.appending(path: "\(titleID)-\(stamp)-\(UUID().uuidString.prefix(8))",
                                           directoryHint: .isDirectory)
            let backupData = try dataDirectory(on: folder)
            do {
                try manager.createDirectory(at: backupData.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: destination, to: backupData)
            }
            catch {
                try? manager.removeItem(at: folder)
                throw error
            }
            backup = folder
        }

        // Keep the active directory intact until the replacement is prepared in full.
        let result = renamex_np(stage.path, destination.path, existing ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL))
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return backup
    }

    private var unsafeDirectory: StudioError { StudioError("3DS 存档目录含有符号链接或无法识别的文件。") }

    private func dataDirectory(on sdCard: URL) throws -> URL {
        guard sdCard.isFileURL else { throw unsafeDirectory }
        var current = sdCard.resolvingSymlinksInPath().standardizedFileURL
        if let type = try itemType(current), type != .typeDirectory { throw unsafeDirectory }
        for component in components {
            current = current.appending(path: component, directoryHint: .isDirectory)
            if let type = try itemType(current), type != .typeDirectory { throw unsafeDirectory }
        }
        return current
    }

    private func itemType(_ url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }

    private func hasFormatMetadata(at url: URL) throws -> Bool {
        guard let type = try itemType(url) else { return false }
        guard type == .typeRegular, try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 16 else {
            throw StudioError("存档的 Azahar 格式资料无法读取。")
        }
        return true
    }

    private func sameDirectory(_ first: URL, _ second: URL) throws -> Bool {
        guard try itemType(first) == .typeDirectory, try itemType(second) == .typeDirectory,
              let firstID = try first.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              let secondID = try second.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else {
            return false
        }
        return firstID.isEqual(secondID)
    }

    private func validateContents(of directory: URL) throws -> Bool {
        guard try itemType(directory) == .typeDirectory else { throw unsafeDirectory }
        var error: Error?
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                           errorHandler: { _, failure in error = failure; return false }) else {
            throw unsafeDirectory
        }
        var containsFiles = false
        for case let file as URL in entries {
            switch try itemType(file) {
            case .typeDirectory: break
            case .typeRegular: if file.lastPathComponent != ".DS_Store" { containsFiles = true }
            default: throw unsafeDirectory
            }
        }
        if let error { throw error }
        return containsFiles
    }
}

import Foundation
import ROMCatalog

struct ThreeDSInstalledApplication: Codable, Hashable, Sendable {
    let titleID: UInt64
    let fingerprint: String
    let programHash: String
    let mainRelativePath: String
    let programSize: UInt64

    private static let zeroID = String(repeating: "0", count: 32)

    static func prepare(_ game: Game, gameDirectory: URL, sdCard: URL) throws -> Self {
        let files = FileManager.default
        try files.createDirectory(at: gameDirectory, withIntermediateDirectories: true)
        guard try itemType(gameDirectory) == .typeDirectory else { throw invalidInstall }
        let access = try SaveProfileAccess(gameDirectory)
        defer { withExtendedLifetime(access) {} }

        if let installed = game.threeDSInstalledApplication,
           try installed.hasContent(in: sdCard) {
            _ = try installed.program(in: sdCard)
            return installed
        }

        let archive = try ThreeDSApplicationArchive.inspect(game.url)
        let installed = Self(titleID: archive.titleID, fingerprint: archive.fingerprint,
                             programHash: archive.programHash, mainRelativePath: archive.mainRelativePath,
                             programSize: archive.programSize)
        guard game.threeDSInstalledApplication.map({ $0 == installed }) != false else {
            throw StudioError("原软件包和已有安装的内容不同。请选择原来的 3DS 本体备份。")
        }

        let parent = try installed.titleDirectory(in: sdCard, create: true)
        let content = parent.appending(path: "content", directoryHint: .isDirectory)
        if try installed.hasContent(in: sdCard) {
            // The content may already be published if a prior launch stopped before updating the library.
            _ = try installed.program(in: sdCard)
            return installed
        }

        let stage = parent.appending(path: ".studio-install-\(UUID())", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: stage) }
        try archive.extract(to: stage)
        try Task.checkCancellation()
        try files.moveItem(at: stage, to: content)
        return installed
    }

    func program(in sdCard: URL) throws -> URL {
        let content = try titleDirectory(in: sdCard, create: false).appending(path: "content", directoryHint: .isDirectory)
        guard try Self.itemType(content) == .typeDirectory else { throw Self.invalidInstall }
        let tmd = content.appending(path: "00000000.tmd")
        guard try Self.itemType(tmd) == .typeRegular,
              let metadata = try? ThreeDSUpdateArchive.installedMetadata(tmd, updateTitleID: titleID),
              metadata.fingerprint == fingerprint, metadata.mainRelativePath == mainRelativePath,
              metadata.mainSize == programSize else { throw Self.invalidInstall }

        let subpath = mainRelativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard let filename = subpath.last,
              filename.hasSuffix(".app"), filename.count == 12,
              filename.dropLast(4).allSatisfy({ $0.isASCII && $0.isHexDigit }),
              subpath.count == 1 || (subpath.count == 2 && subpath[0] == "00000000") else {
            throw Self.invalidInstall
        }
        let folder: URL
        if subpath.count == 2 {
            folder = content.appending(path: "00000000", directoryHint: .isDirectory)
            guard try Self.itemType(folder) == .typeDirectory else { throw Self.invalidInstall }
        } else {
            folder = content
        }
        let program = folder.appending(path: String(filename))
        guard try Self.itemType(program) == .typeRegular,
              let size = try program.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, UInt64(size) == programSize else { throw Self.invalidInstall }
        return program
    }

    private func hasContent(in sdCard: URL) throws -> Bool {
        let parent = try titleDirectory(in: sdCard, create: false)
        let content = parent.appending(path: "content", directoryHint: .isDirectory)
        return try Self.itemType(content) != nil
    }

    private func titleDirectory(in sdCard: URL, create: Bool) throws -> URL {
        let kind = titleID >> 32
        guard kind == 0x00040000 || kind == 0x00040002 else { throw Self.invalidInstall }

        let hex = String(format: "%016llx", titleID)
        let parts = ["Azahar", "sdmc", "Nintendo 3DS", Self.zeroID, Self.zeroID, "title",
                     String(hex.prefix(8)), String(hex.suffix(8))]
        var directory = sdCard.deletingLastPathComponent().deletingLastPathComponent()
        for component in parts {
            directory = directory.appending(path: component, directoryHint: .isDirectory)
            if let type = try Self.itemType(directory) {
                guard type == .typeDirectory else { throw Self.invalidInstall }
            } else if create {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
        }
        return directory
    }

    private static func itemType(_ url: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private static var invalidInstall: StudioError {
        StudioError("这份 3DS 安装的资料不完整或已变更。原有游戏进度已保留。")
    }
}

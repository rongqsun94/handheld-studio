import Combine
import Foundation
import ROMCatalog

struct IPadGame: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let platform: ROMPlatform
    let fileName: String
}

enum IPadImportIssue: Error, Equatable, Sendable {
    case unsupportedROMType
    case invalidROM
    case unreadableDuplicate
    case unsupportedDSFileName
    case invalidDSImage(DSSystemImages.Kind)
    case invalidSourceFile
    case sourceChanged
}

@MainActor
final class IPadLibrary: ObservableObject {
    @Published private(set) var games: [IPadGame] = []
    @Published private(set) var installedDSFiles: [String] = []
    private let storage: IPadLibraryStorage

    init(root: URL = URL.applicationSupportDirectory.appending(path: "HandheldStudio", directoryHint: .isDirectory)) {
        storage = IPadLibraryStorage(root: root)
        games = storage.readGames()
        installedDSFiles = storage.readDSFiles()
    }

    func importROM(_ source: URL) async throws -> IPadGame {
        let game = try await storage.importROM(source)
        if !games.contains(where: { $0.id == game.id && $0.platform == game.platform }) {
            games.append(game)
            games.sort { Self.titleOrder($0, $1) }
        }
        return game
    }

    func importDSFile(_ source: URL) async throws -> String {
        let kind = try await storage.importDSFile(source)
        installedDSFiles = storage.readDSFiles()
        return kind.rawValue
    }

    func romURL(for game: IPadGame) -> URL {
        storage.gameFolder(game).appending(path: game.fileName)
    }

    func saveFolder(for game: IPadGame) -> URL {
        storage.root.appending(path: "Saves", directoryHint: .isDirectory)
            .appending(path: game.platform.rawValue, directoryHint: .isDirectory)
            .appending(path: game.id, directoryHint: .isDirectory)
    }

    var dsSystemFolder: URL { storage.dsSystemFolder }

    nonisolated fileprivate static func titleOrder(_ a: IPadGame, _ b: IPadGame) -> Bool {
        let order = a.title.localizedStandardCompare(b.title)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }
}

// Serialize imports from Files and the network so duplicate uploads cannot replace library entries.
private actor IPadLibraryStorage {
    private static let platforms: [ROMPlatform] = [.gb, .gbc, .gba, .nds]
    private static let sizeLimit: [ROMPlatform: Int] = [
        .gb: 8 * 1024 * 1024, .gbc: 8 * 1024 * 1024, .gba: 32 * 1024 * 1024, .nds: 512 * 1024 * 1024,
    ]
    nonisolated let root: URL
    private let catalog = PokemonCatalog.defaultURL().flatMap { try? PokemonCatalog.load(at: $0) }

    init(root: URL) { self.root = root }

    nonisolated private var gamesFolder: URL { root.appending(path: "Games", directoryHint: .isDirectory) }

    nonisolated var dsSystemFolder: URL { root.appending(path: "Nintendo DS", directoryHint: .isDirectory) }

    nonisolated func gameFolder(_ game: IPadGame) -> URL {
        gamesFolder.appending(path: game.platform.rawValue, directoryHint: .isDirectory)
            .appending(path: game.id, directoryHint: .isDirectory)
    }

    nonisolated func readGames() -> [IPadGame] {
        Self.platforms.flatMap { platform in
            let parent = gamesFolder.appending(path: platform.rawValue, directoryHint: .isDirectory)
            let entries = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil,
                                                                      options: [.skipsHiddenFiles])) ?? []
            return entries.compactMap { directory -> IPadGame? in
                guard let game = readGame(at: directory), game.id == directory.lastPathComponent,
                      game.platform == platform,
                      let suffix = ROMPlatform.fromExtension((game.fileName as NSString).pathExtension),
                      Self.platforms.contains(suffix),
                      game.fileName == URL(fileURLWithPath: game.fileName).lastPathComponent,
                      FileManager.default.isReadableFile(atPath: directory.appending(path: game.fileName).path)
                else { return nil }
                return game
            }
        }.sorted(by: IPadLibrary.titleOrder)
    }

    nonisolated func readDSFiles() -> [String] {
        let images = DSSystemImages(folder: dsSystemFolder)
        return DSSystemImages.Kind.allCases.filter { images.status($0) == .available }.map(\.rawValue)
    }

    func importROM(_ source: URL) throws -> IPadGame {
        let suffix = source.pathExtension.lowercased()
        guard let hint = ROMPlatform.fromExtension(suffix), let limit = Self.sizeLimit[hint] else {
            throw IPadImportIssue.unsupportedROMType
        }
        let stage = try makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: stage) }
        let name = "Game.\(suffix)"
        let stagedROM = stage.appending(path: name)
        try copy(source, to: stagedROM, limit: limit)
        try Task.checkCancellation()

        guard let inspection = ROMInspection.inspect(stagedROM, includeCartridgeSHA1: true),
              inspection.header == .valid,
              let hash = inspection.cartridgeSHA1 ?? (inspection.identity?.kind == .sha1 ? inspection.identity?.value : nil)
        else {
            throw IPadImportIssue.invalidROM
        }
        let title = catalog?.match(inspection)?.title.name ?? source.deletingPathExtension().lastPathComponent
        let game = IPadGame(id: hash.lowercased(), title: title, platform: inspection.platform, fileName: name)
        let destination = gameFolder(game)
        if let saved = readGame(at: destination), saved.id == game.id, saved.platform == game.platform {
            let existing = destination.appending(path: saved.fileName)
            if FileManager.default.isReadableFile(atPath: existing.path) { return saved }
            // Do not replace a folder that no longer matches its library entry.
            throw IPadImportIssue.unreadableDuplicate
        }
        try JSONEncoder().encode(game).write(to: stage.appending(path: "Game.json"), options: .atomic)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: stage, to: destination)
        return game
    }

    func importDSFile(_ source: URL) throws -> DSSystemImages.Kind {
        guard let kind = DSSystemImages.Kind(rawValue: source.lastPathComponent.lowercased()) else {
            throw IPadImportIssue.unsupportedDSFileName
        }
        let stage = try makeStagingFolder()
        defer { try? FileManager.default.removeItem(at: stage) }
        try copy(source, to: stage.appending(path: kind.rawValue), limit: 512 * 1024)
        let images = DSSystemImages(folder: stage)
        guard let bytes = try images.readAvailable()[kind] else {
            throw IPadImportIssue.invalidDSImage(kind)
        }
        try FileManager.default.createDirectory(at: dsSystemFolder, withIntermediateDirectories: true)
        try bytes.write(to: dsSystemFolder.appending(path: kind.rawValue), options: .atomic)
        return kind
    }

    nonisolated private func readGame(at directory: URL) -> IPadGame? {
        guard let bytes = try? Data(contentsOf: directory.appending(path: "Game.json")) else { return nil }
        return try? JSONDecoder().decode(IPadGame.self, from: bytes)
    }

    private func makeStagingFolder() throws -> URL {
        let directory = root.appending(path: "Imports", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func copy(_ source: URL, to destination: URL, limit: Int) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        if scoped {
            var coordinatorError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinatorError) {
                do { try Self.copyRegularFile($0, to: destination, limit: limit) }
                catch { copyError = error }
            }
            if let error = coordinatorError as Error? ?? copyError { throw error }
        } else {
            try Self.copyRegularFile(source, to: destination, limit: limit)
        }
    }

    private static func copyRegularFile(_ source: URL, to destination: URL, limit: Int) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let attributes = try source.resourceValues(forKeys: keys)
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, size > 0, size <= limit else {
            throw IPadImportIssue.invalidSourceFile
        }
        try FileManager.default.copyItem(at: source, to: destination)
        let copied = try destination.resourceValues(forKeys: keys)
        guard copied.isRegularFile == true, copied.isSymbolicLink != true, copied.fileSize == size else {
            throw IPadImportIssue.sourceChanged
        }
    }
}

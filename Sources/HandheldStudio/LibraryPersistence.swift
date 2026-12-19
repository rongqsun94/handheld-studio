import Foundation

/// Owns the on-disk game archive. A revision orders observations on this Library's UI cache.
final class LibraryPersistence: @unchecked Sendable {
    struct Snapshot: Sendable {
        let revision: UInt64
        let games: [Game]
    }

    struct StaleEdit: Error {
        let latest: Snapshot
        var cause: (any Error)? = nil
    }

    let paths: StudioPaths
    private let bundledSamples: URL?
    private let writeArchive: @Sendable (Data, URL) throws -> Void
    private let revisionLock = NSLock()
    private var revision: UInt64 = 0

    init(paths: StudioPaths, bundledSamples: URL? = nil,
         writeArchive: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.paths = paths
        self.bundledSamples = bundledSamples
        self.writeArchive = writeArchive
    }

    func edit(expecting expected: [Game]? = nil, cancellable: Bool = false,
              _ change: (inout [Game]) throws -> Void) throws -> Snapshot {
        try FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
        let lock = try SaveProfileAccess(paths.data)
        defer { withExtendedLifetime(lock) {} }
        var updated: [Game]
        do { updated = try readGames() }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            updated = []
        }
        if let expected, updated != expected { throw StaleEdit(latest: snapshot(updated)) }
        try change(&updated)
        let data = try JSONEncoder().encode(updated)
        if cancellable { try Task.checkCancellation() }
        try writeArchive(data, paths.library)
        return snapshot(updated)
    }

    /// Save/workspace locks stay inside the domain operation until the archive edit has finished.
    func performDownloadPlay(_ action: DSDownloadPlayLibrary.Action, games: [Game],
                             cancellable: Bool = false) throws -> Snapshot? {
        if cancellable { try Task.checkCancellation() }
        let operation = DSDownloadPlayLibrary(paths: paths, games: games)
        var committed: Snapshot?
        try operation.perform(action) { change in
            committed = try edit(cancellable: cancellable, change)
        }
        return committed
    }

    func performSlot2(_ action: Slot2Library.Action, cancellable: Bool = false) throws -> Snapshot? {
        if cancellable { try Task.checkCancellation() }
        var committed: Snapshot?
        try Slot2Library(paths: paths).perform(action) { change in
            committed = try edit(cancellable: cancellable) { games in
                do { try change(&games) }
                catch let stale as Slot2Library.StaleSelection {
                    throw StaleEdit(latest: snapshot(games), cause: stale)
                }
            }
        }
        return committed
    }

    private func snapshot(_ games: [Game]) -> Snapshot {
        revisionLock.withLock {
            revision += 1
            return Snapshot(revision: revision, games: games)
        }
    }

    func readGames() throws -> [Game] {
        let stored = try JSONDecoder().decode([Game].self, from: Data(contentsOf: paths.library))
        guard let bundledSamples else { return stored }
        return stored.map { game in
            let previous = game.url.deletingLastPathComponent()
            let resources = previous.deletingLastPathComponent()
            let contents = resources.deletingLastPathComponent()
            let application = contents.deletingLastPathComponent()
            guard game.url.isFileURL, previous.lastPathComponent == "Test Games", resources.lastPathComponent == "Resources",
                  contents.lastPathComponent == "Contents",
                  game.bundledSample == true || application.lastPathComponent == "Handheld Studio.app",
                  !FileManager.default.fileExists(atPath: game.url.path) else { return game }
            let candidate = bundledSamples.appending(path: game.url.lastPathComponent).resolvingSymlinksInPath()
            guard (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  Platform.detect(candidate) == game.platform else { return game }
            return game.relocatedBundledSample(to: candidate)
        }
    }
}

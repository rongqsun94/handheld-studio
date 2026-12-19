import AppKit
import Darwin
import Foundation
import ROMCatalog

struct DSiGameProfile: Sendable {
    enum Issue: Error, Equatable, Sendable {
        case cartridgeChangedDuringCopy
        case incompleteCartridge
        case missingDSiSave
        case saveSizeMismatch(expected: Int, actual: Int)
        case saveChanged(URL)
        case invalidSave(URL)
    }

    private static let maxSaveSize = 64 * 1024 * 1024
    let directory: URL
    let rom: URL
    let dsSave: URL

    init(game: Game, paths: StudioPaths) {
        directory = paths.gameDirectory(game).appending(path: "DSi", directoryHint: .isDirectory)
        rom = game.url.resolvingSymlinksInPath().standardizedFileURL
        dsSave = paths.dsBatteryURL(game)
    }

    var dsiSave: URL {
        let basename = rom.deletingPathExtension().lastPathComponent
        return directory.appending(path: "Saves", directoryHint: .isDirectory)
            .appending(path: "\(basename).sav")
    }

    var stagedCartridge: URL {
        directory.appending(path: "Cartridge", directoryHint: .isDirectory).appending(path: rom.lastPathComponent)
    }

    var backupDirectory: URL {
        dsSave.deletingLastPathComponent().appending(path: "DSi Save Backups", directoryHint: .isDirectory)
    }

    var hasDSSave: Bool { (try? Self.saveSize(dsSave)) != nil }
    var hasDSiSave: Bool { (try? Self.saveSize(dsiSave)) != nil }

    func prepare(bootingGame: Bool = true) throws {
        let accessed = bootingGame && rom.startAccessingSecurityScopedResource()
        defer { if accessed { rom.stopAccessingSecurityScopedResource() } }
        if bootingGame { try validateCartridge() }
        let files = FileManager.default
        try files.createDirectory(at: dsiSave.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dsiLock = try SaveProfileAccess(directory)
        defer { withExtendedLifetime(dsiLock) {} }
        guard bootingGame else { return }
        try stageCartridge()
        guard try Self.saveSize(dsiSave) == nil, try Self.saveSize(dsSave) != nil else { return }
        let sourceLock = try SaveProfileAccess(dsSave.deletingLastPathComponent())
        defer { withExtendedLifetime(sourceLock) {} }
        if let seed = try Self.readSave(dsSave) { try seed.write(to: dsiSave, options: .atomic) }
    }

    private func stageCartridge() throws {
        let files = FileManager.default
        let target = stagedCartridge
        let parent = target.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let temporary = parent.appending(path: ".copy-\(UUID().uuidString)")
        defer { try? files.removeItem(at: temporary) }
        // The companion runs under its own macOS identity. Stage the file Studio was granted access to.
        if clonefile(rom.path, temporary.path, 0) != 0 {
            try files.copyItem(at: rom, to: temporary)
        }
        guard DSiCartridge.inspect(temporary)?.hasDSiProgram == true else {
            throw Issue.cartridgeChangedDuringCopy
        }
        guard rename(temporary.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    @discardableResult
    func adopt() throws -> URL? {
        try validateCartridge()
        let dsiLock = try SaveProfileAccess(directory)
        defer { withExtendedLifetime(dsiLock) {} }
        guard let progress = try Self.readSave(dsiSave) else { throw Issue.missingDSiSave }
        let files = FileManager.default
        let dsDirectory = dsSave.deletingLastPathComponent()
        try files.createDirectory(at: dsDirectory, withIntermediateDirectories: true)
        let dsLock = try SaveProfileAccess(dsDirectory)
        defer { withExtendedLifetime(dsLock) {} }
        let previous = try Self.readSave(dsSave)
        guard previous != progress else { return nil }
        var backup: URL?
        if let previous {
            guard previous.count == progress.count else {
                throw Issue.saveSizeMismatch(expected: previous.count, actual: progress.count)
            }
            try files.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            let destination = backupDirectory.appending(path: "Game-\(UUID().uuidString).sav")
            try previous.write(to: destination, options: .atomic)
            backup = destination
        }
        try progress.write(to: dsSave, options: .atomic)
        return backup
    }

    private func validateCartridge() throws {
        guard DSiCartridge.inspect(rom)?.hasDSiProgram == true else {
            throw Issue.incompleteCartridge
        }
    }

    private static func readSave(_ file: URL) throws -> Data? {
        guard let length = try saveSize(file) else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: length + 1), bytes.count == length else {
            throw Issue.saveChanged(file)
        }
        return bytes
    }

    private static func saveSize(_ file: URL) throws -> Int? {
        let metadata: URLResourceValues
        do { metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) }
        catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) { return nil }
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              let size = metadata.fileSize, (1...maxSaveSize).contains(size) else {
            throw Issue.invalidSave(file)
        }
        return size
    }
}

@MainActor
enum DSiCompanion {
    enum Issue: Error, Equatable, Sendable {
        case notBundled
        case unsupportedMacOS(minimumVersion: String)
    }

    static func application(in studio: URL = Bundle.main.bundleURL) -> Result<URL, Issue> {
        guard let companion = installed(in: studio) else { return .failure(.notBundled) }
        if let minimum = unsupportedMinimumSystem(for: companion) {
            return .failure(.unsupportedMacOS(minimumVersion: minimum))
        }
        return .success(companion.bundleURL)
    }

    private static func installed(in studio: URL) -> Bundle? {
        let name = "melonDS DSi.app"
        let bundled = studio.appending(path: "Contents/Helpers/\(name)", directoryHint: .isDirectory)
        let adjacent = studio.deletingLastPathComponent().appending(path: "Engines/\(name)", directoryHint: .isDirectory)
        return [bundled, adjacent].compactMap(Bundle.init(url:)).first { bundle in
            (bundle.object(forInfoDictionaryKey: "HandheldStudioDSICompanionVersion") as? Int) == 1
                && bundle.executableURL.map { FileManager.default.isExecutableFile(atPath: $0.path) } == true
        }
    }

    private static func unsupportedMinimumSystem(for companion: Bundle) -> String? {
        guard let minimum = companion.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String else { return nil }
        let components = minimum.split(separator: ".").compactMap { Int($0) }
        guard let major = components.first else { return nil }
        let required = OperatingSystemVersion(majorVersion: major, minorVersion: components.dropFirst().first ?? 0,
                                              patchVersion: components.dropFirst(2).first ?? 0)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(required) ? nil : minimum
    }

    static func launch(_ profile: DSiGameProfile, bootingGame: Bool) async throws {
        let application = try application().get()
        let configuration = NSWorkspace.OpenConfiguration()
        let root = profile.directory.resolvingSymlinksInPath().path
        configuration.arguments = ["--handheld-profile", root]
            + (bootingGame ? ["--", profile.stagedCartridge.resolvingSymlinksInPath().path] : [])
        configuration.createsNewApplicationInstance = true
        configuration.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
    }
}

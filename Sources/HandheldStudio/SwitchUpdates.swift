import Darwin
import Foundation
import ModernPlatforms
import ROMCatalog

struct SwitchUpdateChoices: Codable, Equatable, Hashable, Sendable {
    enum Selection: Codable, Equatable, Hashable, Sendable {
        case emulator, base, package(URL)
    }

    var selection: Selection
    var packages: [URL] = []

    mutating func remove(_ url: URL, fallback: Selection) {
        packages.removeAll { $0 == url }
        if selection == .package(url) { selection = fallback }
    }
}

struct EdenUpdateChoices: Codable, Equatable, Hashable, Sendable {
    var titleID: String
    var choices: SwitchUpdateChoices

    var startup: EdenGameUpdate? {
        guard let id = UInt64(titleID, radix: 16) else { return nil }
        switch choices.selection {
        case .emulator: return nil
        case .base: return EdenGameUpdate(titleID: id, package: nil)
        case .package(let package): return EdenGameUpdate(titleID: id, package: package)
        }
    }
}

struct RyubingUpdateStore: Sendable {
    enum Issue: Error, Equatable, Sendable {
        case configurationBusy
        case configurationChanged
        case configurationUnreadable
        case selectedPackageUnreadable
    }

    let folder: URL
    var document: URL { folder.appending(path: "updates.json") }

    init?(profile: URL, titleID: String) {
        guard let title = SwitchTitleID.normalize(titleID), let number = UInt64(title, radix: 16) else { return nil }
        let nativeID = String(format: "%016llx", number & ~0x1FFF)
        folder = profile.resolvingSymlinksInPath().appending(path: "games/\(nativeID)", directoryHint: .isDirectory)
    }

    func load() throws -> SwitchUpdateChoices { try choices(in: read()) }

    static func checkSelectedUpdate(for game: URL, profile: SwitchSystemProfile) throws {
        let identity = SwitchGameIdentification.inspect(game, keys: profile.keys)
        guard identity.status == .baseGame, let title = identity.titleID, let id = UInt64(title, radix: 16),
              let store = Self(profile: profile.directory, titleID: title),
              let configuration = try? store.read() else { return }
        let selections = configuration.filter { $0.key.caseInsensitiveCompare("selected") == .orderedSame }
        guard selections.count == 1, let path = selections.first?.value as? String,
              path.hasPrefix("/"), !path.utf8.contains(0) else { return }

        // Ryubing can start the base game when an old update path is unavailable.
        do {
            try SwitchUpdateValidation.check(URL(fileURLWithPath: path), game: game, titleID: id, keys: profile.keys)
        } catch let conflict as SwitchUpdateValidation.Issue {
            throw conflict
        } catch ModernLaunchError.switchUpdateInvalid {
            return
        }
    }

    func save(_ update: SwitchUpdateChoices, previous: SwitchUpdateChoices) throws {
        let files = FileManager.default
        try validateLocation()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let lockPath = folder.appending(path: ".studio-updates.lock")
        let lock = open(lockPath.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        var info = stat()
        guard fstat(lock, &info) == 0, info.st_mode & S_IFMT == S_IFREG, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw Issue.configurationBusy
        }
        var contents = try read()
        guard try choices(in: contents) == previous else {
            throw Issue.configurationChanged
        }
        let selected: String
        if case .package(let url) = update.selection {
            guard update.packages.contains(url), files.isReadableFile(atPath: url.path) else {
                throw Issue.selectedPackageUnreadable
            }
            selected = url.path
        } else {
            selected = ""
        }
        contents = contents.filter { !["selected", "paths"].contains($0.key.lowercased()) }
        contents["selected"] = selected
        contents["paths"] = update.packages.map(\.path)
        let result = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try result.write(to: document, options: .atomic)
    }

    private func choices(in contents: [String: Any]) throws -> SwitchUpdateChoices {
        let native = Dictionary(contents.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        guard (native["paths"] == nil || native["paths"] is [String]),
              (native["selected"] == nil || native["selected"] is String) else { throw Issue.configurationUnreadable }
        let selected = native["selected"] as? String ?? ""
        let paths = native["paths"] as? [String] ?? []
        guard (selected.isEmpty || selected.hasPrefix("/")), paths.allSatisfy({ $0.hasPrefix("/") }) else {
            throw Issue.configurationUnreadable
        }
        var seen: Set<URL> = []
        let urls = (paths + (selected.isEmpty ? [] : [selected])).map { URL(fileURLWithPath: $0) }.filter { seen.insert($0).inserted }
        return SwitchUpdateChoices(selection: selected.isEmpty ? .base : .package(URL(fileURLWithPath: selected)), packages: urls)
    }

    private func read() throws -> [String: Any] {
        try validateLocation()
        guard try Self.fileType(at: document) != nil else { return [:] }
        guard try Self.fileType(at: document) == .typeRegular else { throw Issue.configurationUnreadable }
        let file = try FileHandle(forReadingFrom: document)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 1_048_577), data.count <= 1_048_576,
              let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Issue.configurationUnreadable
        }
        return result
    }

    private func validateLocation() throws {
        for directory in [folder.deletingLastPathComponent(), folder] {
            if let type = try Self.fileType(at: directory), type != .typeDirectory { throw Issue.configurationUnreadable }
        }
    }

    private static func fileType(at location: URL) throws -> FileAttributeType? {
        do { return try FileManager.default.attributesOfItem(atPath: location.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }
}

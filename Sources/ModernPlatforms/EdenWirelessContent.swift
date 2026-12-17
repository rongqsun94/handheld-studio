import Foundation
import OSLog
import ROMCatalog

public struct EdenWirelessContent: Sendable {
    public struct Selection: Sendable {
        let update: EdenGameUpdate?
        let dlc: EdenGameDLC?

        public init(update: EdenGameUpdate? = nil, dlc: EdenGameDLC? = nil) {
            self.update = update
            self.dlc = dlc
        }

        var isEmpty: Bool { update == nil && dlc == nil }

        var changesExternalPaths: Bool {
            if update?.package != nil { return true }
            if case .additionalPackages(let packages) = dlc?.mode { return !packages.isEmpty }
            return false
        }

        var label: String {
            var parts = [String]()
            if let update { parts.append(update.package?.lastPathComponent ?? "本体（禁用更新）") }
            switch dlc?.mode {
            case .disabled: parts.append("禁用 DLC")
            case .additionalPackages(let packages): parts.append("DLC 包 × \(Set(packages.map { $0.resolvingSymlinksInPath() }).count)")
            case nil: break
            }
            return parts.joined(separator: " · ")
        }
    }

    let first: Selection?
    let second: Selection?

    public init(first: Selection?, second: Selection?) {
        self.first = first
        self.second = second
    }

    func prepare(games: [URL], environments: [[String: String]], application: URL) throws -> EdenWirelessContentSession {
        guard games.count == 2 else { throw EdenWirelessContentIssue.invalidProfiles }
        let locations = try Self.validatedLocations(environments)

        var prepared = EdenWirelessContentSession(environments: environments, labels: [nil, nil], profiles: [:])
        do {
            for (index, choice) in [first, second].enumerated() {
                guard let choice, !choice.isEmpty else { continue }
                let environment = environments[index]
                guard let profile = SwitchSystemProfile(engine: .eden, application: application, environment: environment),
                      !profile.usesPortableEdenConfiguration,
                      profile.edenConfiguration?.resolvingSymlinksInPath().path == locations[index].configuration.path else {
                    throw EdenWirelessContentIssue.invalidProfiles
                }
                if case .additionalPackages(let packages) = choice.dlc?.mode, !packages.isEmpty,
                   profile.keyFinding != .found {
                    throw EdenWirelessContentIssue.missingKeys(index + 1)
                }
                if profile.keyFinding == .found {
                    try Self.validateKnownTitleIDs(choice, game: games[index], keys: profile.keys, player: index + 1)
                }
                let location = locations[index]
                let session = try EdenUpdateSession.create(for: choice.update, dlc: choice.dlc, game: games[index],
                                                           application: application, environment: environment,
                                                           workingDirectory: location.data)
                prepared.profiles[index] = .init(session: session, destination: location.configuration,
                                                  workingDirectory: location.data, original: location.settings,
                                                  restoreExternalPaths: choice.changesExternalPaths)
                prepared.profiles[index]?.initial = try EdenWirelessContentSession.settings(at: session.configuration.appending(path: "eden"))
                prepared.environments[index]["XDG_CONFIG_HOME"] = session.configuration.path
                prepared.labels[index] = choice.label
            }
            return prepared
        } catch {
            prepared.discard()
            throw error
        }
    }

    private static func validateKnownTitleIDs(_ choice: Selection, game: URL, keys: URL, player: Int) throws {
        func family(_ archive: URL) -> UInt64? {
            guard let id = try? SwitchDLCArchive.baseTitleID(archive, keys: keys) else { return nil }
            return UInt64(id, radix: 16)
        }
        let gameID = family(game)
        for selectedID in [choice.update?.titleID, choice.dlc?.titleID].compactMap({ $0 }) {
            if let gameID, selectedID & ~0x1FFF != gameID {
                throw EdenWirelessContentIssue.titleMismatch(player)
            }
        }
        if let update = choice.update, let package = update.package,
           let updateID = family(package), updateID != update.titleID & ~0x1FFF {
            throw EdenWirelessContentIssue.titleMismatch(player)
        }
    }

    private static func validatedLocations(_ environments: [[String: String]]) throws
        -> [(configuration: URL, data: URL, settings: [String: Data])] {
        guard environments.count == 2 else { throw EdenWirelessContentIssue.invalidProfiles }
        var playerRoots = Set<URL>()
        return try environments.enumerated().map { index, environment in
            guard let config = environment["XDG_CONFIG_HOME"], config.hasPrefix("/"),
                  let data = environment["XDG_DATA_HOME"], data.hasPrefix("/") else {
                throw EdenWirelessContentIssue.invalidProfiles
            }
            let dataDirectory = URL(fileURLWithPath: data, isDirectory: true).standardizedFileURL
            let configuration = URL(fileURLWithPath: config, isDirectory: true).standardizedFileURL
            let root = dataDirectory.deletingLastPathComponent().resolvingSymlinksInPath()
            let workingDirectory = root.appending(path: dataDirectory.lastPathComponent, directoryHint: .isDirectory)
            let settingsRoot = root.appending(path: configuration.lastPathComponent, directoryHint: .isDirectory)
            guard configuration.deletingLastPathComponent().resolvingSymlinksInPath().path == root.path,
                  dataDirectory.resolvingSymlinksInPath().path == workingDirectory.path,
                  configuration.resolvingSymlinksInPath().path == settingsRoot.path,
                  playerRoots.insert(root).inserted else { throw EdenWirelessContentIssue.invalidProfiles }
            let portable = workingDirectory.appending(path: "user", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: portable.path) {
                throw EdenWirelessContentIssue.portableProfile(index + 1)
            }
            let settingsDirectory = settingsRoot.appending(path: "eden", directoryHint: .isDirectory)
            let settings = try EdenWirelessContentSession.settings(at: settingsDirectory)
            try EdenWirelessContentSession.validateStorage(settings["qt-config.ini"] ?? Data(), in: workingDirectory, player: index + 1)
            return (settingsDirectory, workingDirectory, settings)
        }
    }
}

struct EdenWirelessContentSession: Sendable {
    fileprivate struct Profile: Sendable {
        let session: EdenUpdateSession
        let destination: URL
        let workingDirectory: URL
        let original: [String: Data]
        let restoreExternalPaths: Bool
        var initial: [String: Data] = [:]
    }

    fileprivate(set) var environments: [[String: String]]
    fileprivate(set) var labels: [String?]
    fileprivate var profiles: [Int: Profile]

    private static let mainSettings = "qt-config.ini"
    private static let log = Logger(subsystem: "HandheldStudio", category: "EdenWireless")

    func finish(startedPlayers: Set<Int>) {
        defer { discard() }
        for (index, profile) in profiles where startedPlayers.contains(index) {
            do {
                try Self.persist(profile)
            } catch {
                Self.log.error("Could not persist Eden settings for player \(index + 1): \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    func discard() {
        for profile in profiles.values {
            try? FileManager.default.removeItem(at: profile.session.directory)
        }
    }

    private static func persist(_ profile: Profile) throws {
        let final = try settings(at: profile.session.configuration.appending(path: "eden"))
        guard final != profile.initial else { return }
        let current = try settings(at: profile.destination)
        let files = FileManager.default
        for (relative, bytes) in final where profile.initial[relative] != bytes && current[relative] == profile.original[relative] {
            let destination = profile.destination.appending(path: relative)
            let value: Data
            if relative == mainSettings {
                guard let result = String(data: bytes, encoding: .utf8),
                      let original = String(data: profile.original[relative] ?? Data(), encoding: .utf8) else { continue }
                value = Data(restoringManagedSettings(in: result, from: original, externalPaths: profile.restoreExternalPaths).utf8)
                try validateStorage(value, in: profile.workingDirectory, player: nil)
            } else {
                value = bytes
            }
            guard value != profile.original[relative] else { continue }
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try value.write(to: destination, options: .atomic)
        }
    }

    fileprivate static func settings(at directory: URL) throws -> [String: Data] {
        let expected = directory.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: directory.lastPathComponent)
        guard directory.resolvingSymlinksInPath().path == expected.path else { throw EdenWirelessContentIssue.invalidProfiles }
        var saved = [String: Data]()
        if let data = try regularData(at: directory.appending(path: mainSettings)) { saved[mainSettings] = data }
        for child in ["custom", "input"] {
            let base = expected.appending(path: child, directoryHint: .isDirectory)
            guard base.resolvingSymlinksInPath().path == base.path else {
                throw EdenWirelessContentIssue.invalidProfiles
            }
            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch CocoaError.fileNoSuchFile {
                continue
            }
            for url in entries where url.pathExtension == "ini" {
                if let data = try regularData(at: url) { saved["\(child)/\(url.lastPathComponent)"] = data }
            }
        }
        return saved
    }

    fileprivate static func validateStorage(_ data: Data, in workingDirectory: URL, player: Int?) throws {
        guard let source = String(data: data, encoding: .utf8), !source.utf8.contains(0) else {
            throw EdenWirelessContentIssue.invalidProfiles
        }
        let lines = source.components(separatedBy: .newlines)
        let storageSections = ["Data%20Storage", "Data Storage"]
        let mappedFolders = ["nand": "nand", "sdmc": "sdmc", "save": "nand", "load": "load", "dump": "dump", "tas": "tas"]
        let playerRoot = workingDirectory.deletingLastPathComponent()
        func requireInsidePlayer(_ url: URL) throws {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolved == playerRoot.path || resolved.hasPrefix(playerRoot.path + "/") else {
                throw EdenWirelessContentIssue.externalStorage(player)
            }
        }
        let dataDirectory = workingDirectory.appending(path: "eden", directoryHint: .isDirectory)
        try requireInsidePlayer(dataDirectory)
        for folder in Set(mappedFolders.values) {
            try requireInsidePlayer(dataDirectory.appending(path: folder, directoryHint: .isDirectory))
        }
        for name in storageSections {
            guard let section = section(name, in: lines) else { continue }
            for line in lines[section.dropFirst()] {
                let entry = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard entry.count == 2 else { continue }
                let key = entry[0].trimmingCharacters(in: .whitespaces).lowercased()
                guard key.hasSuffix("_directory"), mappedFolders[String(key.dropLast(10))] != nil else { continue }
                var path = entry[1].trimmingCharacters(in: .whitespaces)
                if path.first == "\"", path.last == "\"" { path = String(path.dropFirst().dropLast()) }
                guard !path.isEmpty else { continue }
                guard !path.hasPrefix("@"), !path.contains("\\"), !path.contains("\"") else {
                    throw EdenWirelessContentIssue.externalStorage(player)
                }
                try requireInsidePlayer(URL(fileURLWithPath: path, isDirectory: true, relativeTo: workingDirectory))
            }
        }
    }

    private static func regularData(at url: URL) throws -> Data? {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        }
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= 8 * 1024 * 1024 else {
            throw EdenWirelessContentIssue.invalidProfiles
        }
        return try Data(contentsOf: url)
    }

    static func restoringManagedSettings(in output: String, from original: String, externalPaths: Bool) -> String {
        let originalLines = original.components(separatedBy: .newlines)
        var result = output.components(separatedBy: .newlines)
        restoreSection("DisabledAddOns", in: &result, from: originalLines)
        if externalPaths {
            restoreSection("UI", in: &result, from: originalLines, matching: {
                $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("paths\\external_content_dirs\\")
            })
        }
        return result.joined(separator: "\n")
    }

    private static func restoreSection(_ name: String, in output: inout [String], from original: [String],
                                       matching: ((String) -> Bool)? = nil) {
        let source = section(name, in: original)
        let target = section(name, in: output)
        if let matching {
            let restored = source.map { original[$0.dropFirst()].filter(matching) } ?? []
            if let target {
                let retained = output[target.dropFirst()].filter { !matching($0) }
                output.replaceSubrange(target.dropFirst(), with: retained + restored)
            } else if !restored.isEmpty {
                output.append(contentsOf: ["[\(name)]"] + restored)
            }
        } else if let target {
            output.replaceSubrange(target, with: source.map { Array(original[$0]) } ?? [])
        } else if let source {
            output.append(contentsOf: original[source])
        }
    }

    private static func section(_ name: String, in lines: [String]) -> Range<Int>? {
        let header = "[\(name)]"
        guard let start = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(header) == .orderedSame
        }) else { return nil }
        let end = lines[(start + 1)...].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }
            ?? lines.endIndex
        return start..<end
    }
}

private enum EdenWirelessContentIssue: LocalizedError {
    case invalidProfiles
    case missingKeys(Int)
    case portableProfile(Int)
    case externalStorage(Int?)
    case titleMismatch(Int)

    var errorDescription: String? {
        switch self {
        case .invalidProfiles: "Eden 联机配置文件无法安全使用。请检查两位玩家各自的设置目录。"
        case .missingKeys(let player): "玩家 \(player) 缺少可读取的 Switch 密钥。请先取消同步并打开联机窗口，在该窗口导入系统资料。"
        case .portableProfile(let player): "玩家 \(player) 的联机存储中有优先使用的 Eden 便携目录。请移出该 user 文件夹，保留玩家各自的 XDG 配置。"
        case .externalStorage(let player):
            if let player { "玩家 \(player) 的 Eden 存储路径在其联机目录以外。请为该玩家选择联机目录内的存储路径。" }
            else { "Eden 存储路径在该玩家的联机目录以外。" }
        case .titleMismatch(let player): "玩家 \(player) 所选内容与游戏本体的 Title ID 不匹配。请核对游戏库里的 Eden 更新和 DLC。"
        }
    }
}

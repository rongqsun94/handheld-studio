import Darwin
import Foundation
import ROMCatalog

enum RyubingWirelessProfiles {
    private static let configName = "Config.json"
    private static let defaultsName = "Ryubing-Wireless-Defaults.json"
    private static let configVersion = 70

    enum Issue: LocalizedError, Equatable {
        case invalidProfiles, bundleConfiguration, missingDefaults, invalidConfiguration, unresolvedThreading

        var errorDescription: String? {
            switch self {
            case .invalidProfiles: "无法为两位玩家建立独立的 Ryubing 联机资料目录。"
            case .bundleConfiguration: "当前 Ryubing 的应用包内设置优先。请使用游戏库随附的 Ryubing 开启联机。"
            case .missingDefaults: "找不到 Ryubing 联机的默认设置文件。"
            case .invalidConfiguration: "无法读取联机用的 Ryubing 设置。请在对应的玩家目录中检查 Config.json。"
            case .unresolvedThreading: "无法识别本次游戏的 Title ID，而 Ryubing 联机资料中存在不同的游戏渲染线程设置。"
            }
        }
    }

    static func prepare(
        games: [URL], root: URL, application: URL, passphrase: String,
        ryubingHomebrewProfile: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser, defaults: URL? = nil
    ) throws -> [URL] {
        guard games.count == 2, root.isFileURL, !passphrase.isEmpty else { throw Issue.invalidProfiles }
        let files = FileManager.default
        let localSettings = application.appending(path: "Contents/MacOS/\(configName)")
        if try attributes(of: localSettings) != nil { throw Issue.bundleConfiguration }

        let parent = root.resolvingSymlinksInPath().standardizedFileURL
        let players = [1, 2].map { parent.appending(path: "Player \($0)", directoryHint: .isDirectory) }
        let sources = try games.map { game in
            guard let profile = SwitchSystemProfile(engine: .ryubing, application: application, environment: environment,
                                                    home: home, game: game, ryubingHomebrewProfile: ryubingHomebrewProfile),
                  !isInside(profile.directory, parent) else { throw Issue.invalidProfiles }
            return profile
        }
        for player in players {
            try files.createDirectory(at: player, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try validateWritableTree(player)
        }
        guard let templateURL = defaults ?? defaultSettingsURL(),
              let template = try configuration(at: templateURL) else { throw Issue.missingDefaults }
        let settings = try zip(zip(players, sources), games).map { participant, game in
            let (player, source) = participant
            return try configurationTargets(player: player, source: source, game: game, template: template)
        }
        for (player, source) in zip(players, sources) {
            try copyKeys(from: source, to: player, home: home)
            try copyFirmware(from: source.firmware, to: player)
        }
        for targets in settings {
            for (destination, existingValues) in targets {
                var values = existingValues
                values["multiplayer_mode"] = 1 // LdnRyu in 1.3.3
                values["ldn_server"] = "127.0.0.1"
                values["multiplayer_disable_p2p"] = true
                values["multiplayer_ldn_passphrase"] = passphrase
                values["enable_internet_access"] = false
                values["enable_discord_integration"] = false
                values["check_updates_on_start"] = false
                values["focus_lost_action_type"] = "DoNothing"
                values["enable_gdb_stub"] = false
                values["graphics_shaders_dump_path"] = ""
                try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])
                    .write(to: destination, options: .atomic)
            }
        }
        return players
    }

    static func prepareContent(
        games: [URL], players: [URL], root: URL, application: URL, following: RyubingWirelessContent?,
        ryubingHomebrewProfile: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> RyubingWirelessContentSession? {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let expected = (1...2).map { root.appending(path: "Player \($0)", directoryHint: .isDirectory).standardizedFileURL.path }
        guard games.count == 2, players.map({ $0.standardizedFileURL.path }) == expected else { throw Issue.invalidProfiles }
        try RyubingWirelessContentOverlay.restore(root: root)
        guard let following else { return nil }

        let selections: [RyubingWirelessContentOverlay.PlayerContent] = try games.enumerated().compactMap { index, game in
            try Task.checkCancellation()
            guard following.players[index],
                  let solo = SwitchSystemProfile(engine: .ryubing, application: application, environment: environment,
                                                 home: home, game: game, ryubingHomebrewProfile: ryubingHomebrewProfile),
                  !isInside(solo.directory, root) else { return nil }
            let identity = SwitchGameIdentification.inspect(game, keys: solo.keys)
            guard identity.status == .baseGame, let id = identity.titleID?.lowercased() else { return nil }
            let selection = try RyubingWirelessContentOverlay.selection(for: id, profile: solo, game: game)
            return RyubingWirelessContentOverlay.PlayerContent(number: index + 1, titleID: id, selection: selection)
        }
        return try RyubingWirelessContentOverlay.activate(selections, root: root)
    }

    private static func defaultSettingsURL() -> URL? {
        let source = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: "Resources")
        return [Bundle.main.resourceURL, source].compactMap { $0?.appending(path: defaultsName) }
            .first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    private static func configurationTargets(player: URL, source: SwitchSystemProfile, game: URL,
                                             template: [String: Any]) throws -> [(URL, [String: Any])] {
        let main = player.appending(path: configName)
        let sourceSettings = source.directory.appending(path: configName).resolvingSymlinksInPath()
        // An out-of-date solo template is left to Ryubing's normal migrator. New player
        // roots use the same schema as the signed simulator distributed with Studio.
        let inherited = (try? configuration(at: sourceSettings)) ?? template
        var global = try configuration(at: main) ?? inherited
        let gameFolder = player.appending(path: "games", directoryHint: .isDirectory)
        let gameProfiles = try directoryEntries(gameFolder).filter {
            $0.lastPathComponent.utf8.count == 16 && UInt64($0.lastPathComponent, radix: 16) != nil
        }
        let local = try gameProfiles.compactMap { profile -> (URL, [String: Any])? in
            let settings = profile.appending(path: configName)
            guard let values = try configuration(at: settings) else { return nil }
            return (settings, values)
        }
        if !local.isEmpty {
            let playerKeys = player.appending(path: "system/prod.keys")
            let keys = FileManager.default.isReadableFile(atPath: playerKeys.path) ? playerKeys : source.keys
            let title = (try? SwitchDLCArchive.baseTitleID(game, keys: keys)) ?? SwitchStandaloneProgram.titleID(for: game)
            if let title {
                if let (_, values) = local.first(where: {
                    $0.0.deletingLastPathComponent().lastPathComponent.caseInsensitiveCompare(title) == .orderedSame
                }) {
                    global["backend_threading"] = threading(in: values)
                }
            } else {
                let settings = Set(local.map { threading(in: $0.1) })
                // Ryubing replaces its process when loading a title override that changes the
                // startup threading mode. With an unknown title all overrides must agree.
                guard settings.count == 1, let shared = settings.first else { throw Issue.unresolvedThreading }
                global["backend_threading"] = shared
            }
        }
        return [(main, global)] + local
    }

    private static func threading(in values: [String: Any]) -> String {
        switch (values["backend_threading"] as? String)?.lowercased() {
        case "on": "On"
        case "off": "Off"
        default: "Auto"
        }
    }

    private static func configuration(at file: URL) throws -> [String: Any]? {
        guard let attrs = try attributes(of: file) else { return nil }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: file),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              values["version"] as? Int == configVersion else { throw Issue.invalidConfiguration }
        return values
    }

    private static func isInside(_ child: URL, _ parent: URL) -> Bool {
        let path = child.resolvingSymlinksInPath().path
        return path == parent.path || path.hasPrefix(parent.path + "/")
    }

    private static func validateWritableTree(_ root: URL) throws {
        let manager = FileManager.default
        guard try attributes(of: root)?[.type] as? FileAttributeType == .typeDirectory else {
            throw Issue.invalidProfiles
        }
        var inaccessible = false
        let entries = manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], errorHandler: { _, _ in
            inaccessible = true
            return false
        })
        guard let entries else { throw Issue.invalidProfiles }
        for case let entry as URL in entries {
            if try entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw Issue.invalidProfiles
            }
        }
        if inaccessible { throw Issue.invalidProfiles }
    }

    private static func copyKeys(from source: SwitchSystemProfile, to player: URL, home: URL) throws {
        let files = FileManager.default
        let destination = player.appending(path: "system", directoryHint: .isDirectory)
        try files.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let primary = source.directory.appending(path: "system", directoryHint: .isDirectory)
        let fallbacks = Dictionary(uniqueKeysWithValues: source.ryubingFallbackKeys(home: home).map { ($0.name, $0.file) })
        for name in SwitchSystemProfile.ryubingKeyNames {
            let target = destination.appending(path: name)
            guard try attributes(of: target) == nil else { continue }
            let file = (fallbacks[name] ?? primary.appending(path: name)).resolvingSymlinksInPath()
            if try attributes(of: file)?[.type] as? FileAttributeType == .typeRegular {
                try files.copyItem(at: file, to: target)
            }
        }
    }

    private static func copyFirmware(from source: URL, to player: URL) throws {
        let files = FileManager.default
        let parent = player.appending(path: "bis/system/Contents", directoryHint: .isDirectory)
        let registered = parent.appending(path: "registered", directoryHint: .isDirectory)
        // A player may have installed their own firmware. Seed an empty registry only.
        if try !directoryEntries(registered).isEmpty || !looseFirmware(in: parent).isEmpty { return }
        let parts = try firmwareParts(in: source)
        let loose = try looseFirmware(in: source.deletingLastPathComponent())
        guard !parts.isEmpty || !loose.isEmpty else { return }

        try files.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = parent.appending(path: ".firmware-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        for (name, members) in parts {
            let folder = stage.appending(path: name, directoryHint: .isDirectory)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            for member in members {
                try files.copyItem(at: member.resolvingSymlinksInPath(), to: folder.appending(path: member.lastPathComponent))
            }
        }
        let registeredNames = Set(parts.map { $0.0.lowercased() })
        for file in loose where !registeredNames.contains(file.lastPathComponent.lowercased()) {
            let folder = stage.appending(path: file.lastPathComponent, directoryHint: .isDirectory)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            try files.copyItem(at: file.resolvingSymlinksInPath(), to: folder.appending(path: "00"))
        }
        let operation = try attributes(of: registered) == nil ? RENAME_EXCL : RENAME_SWAP
        guard renamex_np(stage.path, registered.path, UInt32(operation)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func firmwareParts(in path: URL) throws -> [(String, [URL])] {
        try directoryEntries(path).compactMap { folder in
            let location = folder.resolvingSymlinksInPath()
            let name = folder.deletingPathExtension().lastPathComponent
            guard name.utf8.count == 32, name.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }),
                  try attributes(of: location)?[.type] as? FileAttributeType == .typeDirectory else { return nil }
            let members = try directoryEntries(location).filter { file in
                try attributes(of: file.resolvingSymlinksInPath())?[.type] as? FileAttributeType == .typeRegular
            }
            return members.isEmpty ? nil : (folder.lastPathComponent, members)
        }
    }

    private static func looseFirmware(in path: URL) throws -> [URL] {
        try directoryEntries(path).filter { file in
            guard file.pathExtension.lowercased() == "nca" else { return false }
            return try attributes(of: file.resolvingSymlinksInPath())?[.type] as? FileAttributeType == .typeRegular
        }
    }

    private static func directoryEntries(_ directory: URL) throws -> [URL] {
        let directory = directory.resolvingSymlinksInPath()
        guard try attributes(of: directory) != nil else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    private static func attributes(of file: URL) throws -> [FileAttributeKey: Any]? {
        do { return try FileManager.default.attributesOfItem(atPath: file.path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }
}

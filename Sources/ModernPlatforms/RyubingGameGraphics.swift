import Foundation
import ROMCatalog

enum RyubingGameGraphics {
    enum Issue: LocalizedError, Equatable {
        case missingProfileConfiguration, invalidProfileConfiguration, bundleConfiguration, unresolvedThreadingConfiguration

        var errorDescription: String? {
            switch self {
            case .missingProfileConfiguration: "请先打开一次 Ryubing，让它建立设置文件，再选择游戏渲染倍率。"
            case .invalidProfileConfiguration: "无法读取 Ryubing 设置文件。请在 Ryubing 中检查并保存设置。"
            case .bundleConfiguration: "这个 Ryubing 应用包内的 Config.json 会优先加载。请选择使用数据目录中设置文件的 Ryubing 应用。"
            case .unresolvedThreadingConfiguration: "无法识别这个游戏的 Title ID。Ryubing 存在与全局设置不同的游戏线程配置，本次无法安全应用所选分辨率。"
            }
        }
    }

    // The windowed frontend prioritizes a Config.json next to its executable, then loads
    // Config.json from the data directory and any override from games/<title ID>.
    // A temporary data directory lets the selected resolution apply without editing either config.
    static func stage(_ scale: SwitchRenderScale, for game: URL, application: URL,
                      profile: SwitchSystemProfile, titleID: String? = nil,
                      home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let files = FileManager.default
        let configName = "Config.json"
        if files.fileExists(atPath: application.appending(path: "Contents/MacOS/\(configName)").path) {
            throw Issue.bundleConfiguration
        }
        let original = profile.directory.resolvingSymlinksInPath().standardizedFileURL
        let config = original.appending(path: configName)
        guard files.fileExists(atPath: config.path) else { throw Issue.missingProfileConfiguration }
        guard var main = try configuration(at: config) else {
            throw Issue.invalidProfileConfiguration
        }

        let staged = temporaryDirectory.appending(path: "HandheldStudio-Ryubing-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: staged, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        do {
            // A fresh profile may have no save or cache directories yet. Direct their first writes
            // to the original profile as well, so cleanup never discards a newly created save.
            for name in ["bis", "games", "mods", "profiles", "sdcard", "system", "screenshots", "Logs"] {
                let directory = original.appending(path: name, directoryHint: .isDirectory)
                try files.createDirectory(at: directory.resolvingSymlinksInPath(), withIntermediateDirectories: true)
            }
            let originalGames = original.appending(path: "games", directoryHint: .isDirectory)
            let originalSystem = original.appending(path: "system", directoryHint: .isDirectory)
            let title = (try? SwitchDLCArchive.baseTitleID(game, keys: profile.keys)?.lowercased()) ?? validTitle(titleID)
            let adjustedGames = try gameConfigurations(in: originalGames, title: title)
            if let title,
               let selected = adjustedGames.first(where: { $0.key.lowercased() == title })?.value {
                // Match startup threading to the effective per-game config, so no replacement
                // process needs the temporary directory after the launcher reports exit.
                main["backend_threading"] = selected["backend_threading"] ?? "Auto"
            } else if title == nil, adjustedGames.values.contains(where: { threading($0) != threading(main) }) {
                throw Issue.unresolvedThreadingConfiguration
            }
            try write(main, scale: scale, to: staged.appending(path: configName))
            let fallbackKeys = profile.ryubingFallbackKeys(home: home)

            var excluded = [configName]
            if !adjustedGames.isEmpty { excluded.append("games") }
            if !fallbackKeys.isEmpty { excluded.append("system") }
            try linkContents(of: original, into: staged, excluding: excluded)

            if !adjustedGames.isEmpty {
                let stageGames = staged.appending(path: "games", directoryHint: .isDirectory)
                try files.createDirectory(at: stageGames, withIntermediateDirectories: false)
                try linkContents(of: originalGames, into: stageGames, excluding: Array(adjustedGames.keys))
                for (titleDirectory, settings) in adjustedGames {
                    let upstream = originalGames.appending(path: titleDirectory, directoryHint: .isDirectory)
                    let destination = stageGames.appending(path: titleDirectory, directoryHint: .isDirectory)
                    for name in ["cache", "gui"] {
                        try files.createDirectory(at: upstream.appending(path: name, directoryHint: .isDirectory)
                            .resolvingSymlinksInPath(), withIntermediateDirectories: true)
                    }
                    try files.createDirectory(at: destination, withIntermediateDirectories: false)
                    // Keep updates.json, dlc.json, UI metadata and game caches attached to the real profile.
                    try linkContents(of: upstream, into: destination, excluding: [configName])
                    try write(settings, scale: scale, to: destination.appending(path: configName))
                }
            }

            if !fallbackKeys.isEmpty {
                let stageSystem = staged.appending(path: "system", directoryHint: .isDirectory)
                try files.createDirectory(at: stageSystem, withIntermediateDirectories: false)
                try linkContents(of: originalSystem, into: stageSystem, excluding: fallbackKeys.map(\.name) + ["Profiles.json"])
                for (name, file) in fallbackKeys {
                    try files.createSymbolicLink(at: stageSystem.appending(path: name), withDestinationURL: file)
                }
                // Ryubing opens this path directly. A link also sends its very first account
                // write to the same profile that holds the saves.
                try files.createSymbolicLink(at: stageSystem.appending(path: "Profiles.json"),
                                             withDestinationURL: profile.accountProfiles)
            }
            return staged
        } catch {
            try? files.removeItem(at: staged)
            throw error
        }
    }

    private static func configuration(at url: URL) throws -> [String: Any]? {
        let path = url.resolvingSymlinksInPath()
        guard try path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any]
    }

    private static func write(_ settings: [String: Any], scale: SwitchRenderScale, to destination: URL) throws {
        var adjusted = settings
        adjusted["res_scale"] = scale.rawValue
        try JSONSerialization.data(withJSONObject: adjusted, options: [.prettyPrinted, .sortedKeys])
            .write(to: destination, options: .atomic)
    }

    private static func validTitle(_ value: String?) -> String? {
        guard let value, value.utf8.count == 16, let number = UInt64(value, radix: 16), number > 0 else { return nil }
        return value.lowercased()
    }

    private static func threading(_ settings: [String: Any]) -> String {
        (settings["backend_threading"] as? String)?.lowercased() ?? "auto"
    }

    private static func gameConfigurations(in games: URL, title: String?) throws -> [String: [String: Any]] {
        let files = FileManager.default
        var configurations: [String: [String: Any]] = [:]
        for directory in try files.contentsOfDirectory(at: games, includingPropertiesForKeys: nil) {
            let name = directory.lastPathComponent
            guard name.utf8.count == 16, UInt64(name, radix: 16) != nil,
                  title == nil || name.lowercased() == title else { continue }
            let config = directory.appending(path: "Config.json")
            // Malformed title configs already fall back to the main config in Ryubing.
            if files.fileExists(atPath: config.path), let settings = try configuration(at: config) {
                configurations[name] = settings
            }
        }
        return configurations
    }

    private static func linkContents(of source: URL, into destination: URL, excluding: [String]) throws {
        let files = FileManager.default
        let excluded = Set(excluding.map { $0.lowercased() })
        for entry in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            where !excluded.contains(entry.lastPathComponent.lowercased()) {
            try files.createSymbolicLink(at: destination.appending(path: entry.lastPathComponent), withDestinationURL: entry)
        }
    }
}

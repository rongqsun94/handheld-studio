import Foundation

public enum AzaharSDCard {
    public enum Issue: LocalizedError, Equatable {
        case unreadableSettings, customLocation, invalidCard, sharedWirelessStorage, virtualSDDisabled

        public var errorDescription: String? {
            switch self {
            case .unreadableSettings: "无法读取 Azahar 的存储设置。请从模拟器确认 SDMC 路径。"
            case .customLocation: "请从 Azahar 的存储设置确认路径，然后选择「自选 SD 卡目录」。"
            case .invalidCard: "请选择 Azahar 的 SDMC 目录，其中包含 Nintendo 3DS 文件夹。"
            case .sharedWirelessStorage: "Azahar 的联机存储指向玩家目录以外。请为该玩家选择联机目录内的 SD 卡和 NAND。"
            case .virtualSDDisabled: "所选 Azahar 配置已关闭虚拟 SD 卡。请先在 Azahar 启用虚拟 SD 卡。"
            }
        }
    }

    public static func compatibility(profile: URL, allowCustomStorage: Bool = true) throws -> URL {
        let data = profile.appending(path: "data/azahar-emu", directoryHint: .isDirectory)
        let config = profile.appending(path: "config/azahar-emu", directoryHint: .isDirectory)
        return try card(data: data, config: config, allowCustomStorage: allowCustomStorage)
    }

    public static func wireless(profile: URL) throws -> URL {
        let root = profile.resolvingSymlinksInPath().standardizedFileURL
        let data = root.appending(path: "data/azahar-emu", directoryHint: .isDirectory)
        let config = root.appending(path: "config/azahar-emu/qt-config.ini")
        guard isOwnedWirelessPath(config, in: root) else { throw Issue.sharedWirelessStorage }
        let settings = try storageSettings(in: config)
        let customCard = try storagePath("sdmc_directory", settings: settings, resolveSymbolicLinks: false)
        let customNAND = try storagePath("nand_directory", settings: settings, resolveSymbolicLinks: false)
        let card = customCard.flatMap { isDirectory($0) ? $0 : nil }
            ?? data.appending(path: "sdmc", directoryHint: .isDirectory)
        let nand = customNAND.flatMap { isDirectory($0) ? $0 : nil }
            ?? data.appending(path: "nand", directoryHint: .isDirectory)
        guard [card, nand, customCard, customNAND].compactMap({ $0 }).allSatisfy({
            isOwnedWirelessPath($0, in: root)
        }) else { throw Issue.sharedWirelessStorage }
        return card
    }

    private static func isOwnedWirelessPath(_ path: URL, in root: URL) -> Bool {
        let canonical = path.standardizedFileURL.path
        return (canonical == root.path || canonical.hasPrefix(root.path + "/")) &&
            canonical == path.resolvingSymlinksInPath().path &&
            (try? path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
    }

    public static func standalone(application: URL,
                                  home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        let folders = try standaloneDirectories(application: application, home: home,
                                                environment: standaloneEnvironment(from: environment))
        return try card(data: folders.data, config: folders.config)
    }

    static func standaloneEnvironment(from environment: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String] {
        environment.filter {
            ["XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"].contains($0.key) && $0.value.hasPrefix("/")
        }
    }

    static func standaloneDirectories(application: URL, home: URL,
                                      environment: [String: String] = [:]) throws -> (data: URL, config: URL) {
        let parent = application.resolvingSymlinksInPath().deletingLastPathComponent()
        let portable = parent.appending(path: "user", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: portable.path) {
            guard isDirectory(portable) else { throw Issue.customLocation }
            return (portable, portable.appending(path: "config", directoryHint: .isDirectory))
        }
        func xdgDirectory(_ key: String, fallback: String) -> URL {
            let root = environment[key].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
                ?? home.appending(path: fallback, directoryHint: .isDirectory)
            return root.appending(path: "azahar-emu", directoryHint: .isDirectory)
        }
        let xdgData = xdgDirectory("XDG_DATA_HOME", fallback: ".local/share")
        let xdgConfig = xdgDirectory("XDG_CONFIG_HOME", fallback: ".config")
        let xdgCache = xdgDirectory("XDG_CACHE_HOME", fallback: ".cache")
        if [xdgData, xdgConfig, xdgCache].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            return (xdgData, xdgConfig)
        }
        let data = home.appending(path: "Library/Application Support/Azahar", directoryHint: .isDirectory)
        return (data, data.appending(path: "config", directoryHint: .isDirectory))
    }

    public static func validateSelection(_ input: URL) throws -> URL {
        guard input.isFileURL, isDirectory(input.appending(path: "Nintendo 3DS", directoryHint: .isDirectory)) else {
            throw Issue.invalidCard
        }
        return input.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func card(data: URL, config: URL, allowCustomStorage: Bool = true) throws -> URL {
        let ini = config.appending(path: "qt-config.ini")
        let settings = try storageSettings(in: ini)
        if explicitValue("use_virtual_sd", in: settings)?.lowercased() == "false" { throw Issue.virtualSDDisabled }
        if !allowCustomStorage, usesCustomStorage(settings) { throw Issue.customLocation }
        if let custom = try storagePath("sdmc_directory", settings: settings) {
            guard isDirectory(custom) else { throw Issue.customLocation }
            return custom
        }
        return data.appending(path: "sdmc", directoryHint: .isDirectory)
    }

    private static func storagePath(_ key: String, settings: [String: String],
                                    resolveSymbolicLinks: Bool = true) throws -> URL? {
        guard usesCustomStorage(settings), var path = explicitValue(key, in: settings), !path.isEmpty else { return nil }
        if path.first == "\"", path.last == "\"" { path = String(path.dropFirst().dropLast()) }
        guard path.hasPrefix("/"), !path.contains("\\"), !path.contains("\"") else { throw Issue.customLocation }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        return resolveSymbolicLinks ? directory.resolvingSymlinksInPath() : directory
    }

    private static func usesCustomStorage(_ settings: [String: String]) -> Bool {
        explicitValue("use_custom_storage", in: settings)?.lowercased() == "true"
    }

    private static func explicitValue(_ key: String, in settings: [String: String]) -> String? {
        settings["\(key)\\default"]?.lowercased() == "true" ? nil : settings[key]
    }

    private static func storageSettings(in ini: URL) throws -> [String: String] {
        let file: FileHandle
        do { file = try FileHandle(forReadingFrom: ini) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return [:] }
        catch { throw Issue.unreadableSettings }
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: 1_048_577), bytes.count <= 1_048_576,
              let contents = String(data: bytes, encoding: .utf8) else { throw Issue.unreadableSettings }
        var inside = false
        var values: [String: String] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("[") {
                inside = value == "[Data%20Storage]" || value == "[Data Storage]"
            } else if inside, let delimiter = value.firstIndex(of: "=") {
                let key = value[..<delimiter].trimmingCharacters(in: .whitespaces)
                values[key] = value[value.index(after: delimiter)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return values
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

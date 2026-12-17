import Foundation

public struct SwitchSystemProfile: Sendable {
    static let edenGraphicsBundleName = "Eden Graphics.app"
    static let edenExitFixBundleName = "Eden Exit Fix.app"
    static let ryubingKeyNames = ["prod.keys", "title.keys", "console.keys", "dev.keys"]

    public enum Finding: Equatable, Sendable {
        case found, missing, empty, unreadable
    }

    public let directory: URL
    public let keys: URL
    public let firmware: URL
    public let modRoot: URL
    public let saveRoot: URL
    public let accountProfiles: URL
    public let edenConfiguration: URL?
    public let usesPortableEdenConfiguration: Bool
    private let engine: ModernEngine
    private var usesRelativeStorage = false

    public init?(
        engine: ModernEngine, application: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        game: URL? = nil,
        ryubingHomebrewProfile: URL? = nil
    ) {
        let parent = application.resolvingSymlinksInPath().deletingLastPathComponent()
        switch engine {
        case .eden:
            let home = Self.absolutePath(environment["HOME"]) ?? home
            let portable = parent.appending(path: "user", directoryHint: .isDirectory)
            if Self.isDirectory(portable) {
                self.init(edenDirectory: portable, configuration: portable.appending(path: "config"),
                          workingDirectory: parent, portable: true)
            } else {
                let data = Self.absolutePath(environment["XDG_DATA_HOME"]) ?? home.appending(path: ".local/share")
                let configuration = Self.absolutePath(environment["XDG_CONFIG_HOME"]) ?? home.appending(path: ".config")
                self.init(edenDirectory: data.appending(path: "eden", directoryHint: .isDirectory),
                          configuration: configuration.appending(path: "eden", directoryHint: .isDirectory),
                          workingDirectory: parent, portable: false)
            }
        case .ryubing:
            let standard = Self.ryubingStandardDirectory(home: home)
            let portable = [application.appending(path: "Contents/MacOS/portable", directoryHint: .isDirectory),
                            parent.appending(path: "portable", directoryHint: .isDirectory)]
                .first(where: Self.isDirectory)
            let custom = Self.ryubingLaunchProfile(for: game, homebrew: ryubingHomebrewProfile, environment: environment)
            let customIsStandard = custom?.standardizedFileURL.path == standard.standardizedFileURL.path
            let directory = (customIsStandard ? nil : custom) ?? portable ?? standard
            let primary = directory.appending(path: "system/prod.keys")
            let keys = Self.ryubingFallbackKey("prod.keys", in: directory, home: home) ?? primary
            self.init(ryubingDirectory: directory, keys: keys)
        default:
            return nil
        }
    }

    public init?(engine: ModernEngine, wirelessPlayer: URL) {
        guard wirelessPlayer.isFileURL, Self.isDirectory(wirelessPlayer),
              wirelessPlayer.standardizedFileURL.path == wirelessPlayer.resolvingSymlinksInPath().path else { return nil }
        switch engine {
        case .eden:
            let working = wirelessPlayer.appending(path: "data", directoryHint: .isDirectory)
            let directory = working.appending(path: "eden", directoryHint: .isDirectory)
            let configuration = wirelessPlayer.appending(path: "config/eden", directoryHint: .isDirectory)
            let portable = working.appending(path: "user", directoryHint: .isDirectory)
            guard Self.isDirectory(directory), Self.isDirectory(configuration), !Self.isDirectory(portable),
                  directory.resolvingSymlinksInPath().path == directory.path,
                  configuration.resolvingSymlinksInPath().path == configuration.path else { return nil }
            self.init(edenDirectory: directory, configuration: configuration, workingDirectory: working, portable: false)
        case .ryubing:
            self.init(ryubingDirectory: wirelessPlayer, keys: wirelessPlayer.appending(path: "system/prod.keys"))
        default:
            return nil
        }
        let prefix = wirelessPlayer.path + "/"
        guard [saveRoot, accountProfiles].allSatisfy({ path in
            let resolved = path.resolvingSymlinksInPath().path
            return resolved == path.standardizedFileURL.path && resolved.hasPrefix(prefix)
        }) else { return nil }
    }

    private init(edenDirectory: URL, configuration: URL, workingDirectory: URL, portable: Bool) {
        engine = .eden
        directory = edenDirectory
        edenConfiguration = configuration
        usesPortableEdenConfiguration = portable
        keys = directory.appending(path: "keys/prod.keys")
        let storage = Self.configuredStorage(in: configuration, relativeTo: workingDirectory)
        let defaultNAND = directory.appending(path: "nand", directoryHint: .isDirectory)
        let nand = storage["nand_directory"]?.url ?? defaultNAND
        let saves = storage["save_directory"].map { $0.url ?? defaultNAND } ?? nand
        firmware = nand.appending(path: "system/Contents/registered", directoryHint: .isDirectory)
        modRoot = storage["load_directory"]?.url ?? directory.appending(path: "load", directoryHint: .isDirectory)
        saveRoot = saves.appending(path: "user/save", directoryHint: .isDirectory)
        accountProfiles = nand.appending(path: "system/save/8000000000000010/su/avators/profiles.dat")
        usesRelativeStorage = storage.values.contains { $0.url != nil && $0.isRelative }
    }

    private init(ryubingDirectory: URL, keys: URL) {
        engine = .ryubing
        directory = ryubingDirectory
        self.keys = keys
        edenConfiguration = nil
        usesPortableEdenConfiguration = false
        firmware = directory.appending(path: "bis/system/Contents/registered", directoryHint: .isDirectory)
        modRoot = directory.appending(path: "mods/contents", directoryHint: .isDirectory)
        saveRoot = directory.appending(path: "bis/user/save", directoryHint: .isDirectory)
        accountProfiles = directory.appending(path: "system/Profiles.json")
    }

    public var keyFinding: Finding { Self.fileFinding(keys) }

    public var firmwareFinding: Finding {
        let manager = FileManager.default
        var folders = [firmware]
        if engine == .ryubing { folders.append(firmware.deletingLastPathComponent()) }
        if engine == .eden, let registered = try? manager.contentsOfDirectory(at: firmware, includingPropertiesForKeys: nil) {
            folders += registered.filter { $0.lastPathComponent.range(of: "^000000[0-9a-fA-F]{2}$", options: .regularExpression) != nil }
        }
        var sawDirectory = false
        var inaccessible = false
        for folder in folders {
            do {
                let entries = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                sawDirectory = true
                for item in entries {
                    let content: URL
                    if engine == .ryubing && folder == firmware {
                        guard Self.isDirectory(item), let first = try manager.contentsOfDirectory(
                            at: item, includingPropertiesForKeys: nil
                        ).first(where: { !Self.isDirectory($0) }) else { continue }
                        content = first
                    } else if engine == .ryubing {
                        guard item.pathExtension == "nca", !Self.isDirectory(item) else { continue }
                        content = item
                    } else {
                        guard item.lastPathComponent.range(of: "^[0-9a-fA-F]{32}(\\.cnmt)?\\.nca$",
                                                           options: .regularExpression) != nil else { continue }
                        content = Self.isDirectory(item) ? item.appending(path: "00") : item
                    }
                    let finding = Self.fileFinding(content)
                    if finding == .found { return .found }
                    if finding == .unreadable { inaccessible = true }
                }
            } catch let error as CocoaError where Self.notFound(error) { }
            catch { inaccessible = true }
        }
        return inaccessible ? .unreadable : (sawDirectory ? .empty : .missing)
    }

    static func edenApplicationForLaunch(_ application: URL) throws -> URL {
        let parent = application.resolvingSymlinksInPath().deletingLastPathComponent()
        let names = ["eden.app", edenGraphicsBundleName.lowercased(), edenExitFixBundleName.lowercased()]
        guard BundledEngineCache.contains(application),
              names.contains(application.lastPathComponent.lowercased()),
              !isDirectory(parent.appending(path: "user")),
              Self(engine: .eden, application: application)?.usesRelativeStorage == false else { return application }
        // Eden changes into the application bundle's parent during startup. Launch the vendor
        // bundle from the cache so the parent's Desktop permission cannot block that operation.
        // This release infers its main executable from the lowercase vendor bundle name.
        return try BundledEngineCache.localCopy(of: application, for: .eden, named: "eden.app")
    }

    static func bundledEdenGraphics(in directory: URL,
                                    host: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL? {
        bundledEdenCompanion(edenGraphicsBundleName, in: directory, host: host)
    }

    static func bundledEdenExitFix(in directory: URL, host: OperatingSystemVersion) -> URL? {
        guard let application = bundledEdenCompanion(edenExitFixBundleName, in: directory, host: host),
              let bundle = Bundle(url: application),
              bundle.object(forInfoDictionaryKey: "HandheldStudioEdenExitFix") as? Bool == true,
              bundle.object(forInfoDictionaryKey: "HandheldStudioEdenQtExitFix") as? Bool == true else {
            return nil
        }
        return application
    }

    private static func bundledEdenCompanion(_ name: String, in directory: URL, host: OperatingSystemVersion) -> URL? {
        #if arch(arm64)
        let application = directory.appending(path: name, directoryHint: .isDirectory)
        guard ModernLauncher.executable(in: application, for: .eden) != nil,
              let value = Bundle(url: application)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String else {
            return nil
        }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        let version = components.compactMap { Int($0) }
        guard (1...3).contains(version.count), components.count == version.count, version.allSatisfy({ $0 >= 0 }) else {
            return nil
        }
        let required = (version[0], version.count > 1 ? version[1] : 0, version.count > 2 ? version[2] : 0)
        let current = (host.majorVersion, host.minorVersion, host.patchVersion)
        return current >= required ? application : nil
        #else
        return nil
        #endif
    }

    static func ryubingProfileOverride(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let raw = environment["HANDHELD_STUDIO_RYUBING_PROFILE"], !raw.isEmpty else { return nil }
        let path = NSString(string: raw).expandingTildeInPath
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    func ryubingFallbackKeys(home: URL) -> [(name: String, file: URL)] {
        guard engine == .ryubing else { return [] }
        return Self.ryubingKeyNames.compactMap { name in
            Self.ryubingFallbackKey(name, in: directory, home: home).map { (name, $0) }
        }
    }

    private static func ryubingStandardDirectory(home: URL) -> URL {
        home.appending(path: "Library/Application Support/Ryujinx", directoryHint: .isDirectory)
    }

    private static func ryubingFallbackKey(_ name: String, in directory: URL, home: URL) -> URL? {
        // Ryubing uses the home key directory only in UserProfile mode. In particular,
        // a custom root that resolves to the user directory still uses Custom mode.
        guard directory.standardizedFileURL.path == ryubingStandardDirectory(home: home).standardizedFileURL.path else {
            return nil
        }
        let local = directory.appending(path: "system/\(name)")
        guard fileFinding(local) == .missing || isDirectory(local) else { return nil }
        let fallback = home.appending(path: ".switch/\(name)")
        let resolved = fallback.resolvingSymlinksInPath()
        guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return fallback
    }

    static func ryubingLaunchProfile(for game: URL?, homebrew: URL?,
                                     environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let custom = ryubingProfileOverride(environment: environment) { return custom }
        guard let game, let homebrew, SwitchStandaloneProgram.usesGameWindow(game) else { return nil }
        return homebrew
    }

    private static func absolutePath(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func notFound(_ error: CocoaError) -> Bool {
        error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    }

    private static func fileFinding(_ url: URL) -> Finding {
        do {
            let values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize,
                  FileManager.default.isReadableFile(atPath: url.path) else { return .unreadable }
            return size > 0 ? .found : .empty
        } catch let error as CocoaError where notFound(error) { return .missing }
        catch { return .unreadable }
    }

    private static func configuredStorage(in config: URL, relativeTo parent: URL) -> [String: (url: URL?, isRelative: Bool)] {
        guard let contents = try? String(contentsOf: config.appending(path: "qt-config.ini"), encoding: .utf8) else { return [:] }
        var inStorageSection = false
        var paths: [String: (url: URL?, isRelative: Bool)] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("[") {
                inStorageSection = ["[data%20storage]", "[data storage]"].contains(text.lowercased())
                continue
            }
            guard inStorageSection, let split = text.firstIndex(of: "=") else { continue }
            let key = text[..<split].trimmingCharacters(in: .whitespaces).lowercased()
            guard ["load_directory", "nand_directory", "save_directory"].contains(key) else { continue }
            let path = text[text.index(after: split)...].trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\"", with: "")
            let option = URL(fileURLWithPath: path, isDirectory: true, relativeTo: parent).standardizedFileURL
            paths[key] = path.isEmpty ? nil : (isDirectory(option) ? option : nil, !path.hasPrefix("/"))
        }
        return paths
    }
}

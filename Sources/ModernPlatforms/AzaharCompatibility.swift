import Foundation

public enum AzaharCompatibility {
    public static let version = "2126.2"
    public static let bundleName = "Azahar \(version).app"

    public static func application() -> URL? {
        application(in: Bundle.main.bundleURL)
    }

    static func application(in studioBundle: URL) -> URL? {
        BundledEngineCache.engineFolders(in: studioBundle).lazy.compactMap { directory in
            let bundle = directory.appending(path: bundleName, directoryHint: .isDirectory)
            guard Bundle(url: bundle)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
                return nil
            }
            return ModernLauncher.installedApplication(for: .azahar, override: bundle)
        }.first
    }

    static func applicationForLaunch(_ application: URL) throws -> URL {
        let parent = application.deletingLastPathComponent().resolvingSymlinksInPath()
        guard BundledEngineCache.contains(application),
              !FileManager.default.fileExists(atPath: parent.appending(path: "user").path) else { return application }

        // The Qt builds use the bundle's parent as their working directory. Use a standard
        // macOS cache location for bundled copies so launching from Desktop needs no folder grant.
        return try BundledEngineCache.localCopy(of: application, for: .azahar)
    }

    static func environment(profile: URL, application: URL) throws -> [String: String] {
        let files = FileManager.default
        let portable = application.resolvingSymlinksInPath().deletingLastPathComponent()
            .appending(path: "user", directoryHint: .isDirectory)
        guard profile.isFileURL, !files.fileExists(atPath: portable.path) else {
            throw ModernLaunchError.azaharProfileConflict
        }
        let root = profile.resolvingSymlinksInPath().standardizedFileURL
        let directories = ["XDG_DATA_HOME": "data", "XDG_CONFIG_HOME": "config", "XDG_CACHE_HOME": "cache"]
        var environment: [String: String] = [:]
        for (key, name) in directories {
            let directory = root.appending(path: name, directoryHint: .isDirectory)
            let userFolder = directory.appending(path: "azahar-emu", directoryHint: .isDirectory)
            guard userFolder.resolvingSymlinksInPath().path == userFolder.path else {
                throw ModernLaunchError.azaharProfileConflict
            }
            // Azahar falls back to the default macOS profile if the XDG folders are missing.
            try files.createDirectory(at: userFolder, withIntermediateDirectories: true)
            environment[key] = directory.path
        }

        let configuration = root.appending(path: "config/azahar-emu/qt-config.ini")
        guard configuration.resolvingSymlinksInPath().path == configuration.path else {
            throw ModernLaunchError.azaharProfileConflict
        }
        // This profile intentionally stays on the compatibility release. Seed it once.
        let defaults = Data("""
        [Renderer]
        graphics_api=2
        graphics_api\\default=false
        [Miscellaneous]
        check_for_update_on_start=false
        check_for_update_on_start\\default=false

        """.utf8)
        if !files.fileExists(atPath: configuration.path) {
            do { try defaults.write(to: configuration, options: .withoutOverwriting) }
            catch CocoaError.fileWriteFileExists { }
        }
        return environment
    }
}

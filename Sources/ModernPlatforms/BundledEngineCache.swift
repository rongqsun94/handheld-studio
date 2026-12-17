import CryptoKit
import Foundation

enum BundledEngineCache {
    static func engineFolders(in studioBundle: URL = Bundle.main.bundleURL) -> [URL] {
        [
            studioBundle.deletingLastPathComponent().appending(path: "Engines", directoryHint: .isDirectory),
            embeddedEngineFolder(in: studioBundle)
        ]
    }

    static func containsEmbedded(_ application: URL, in studioBundle: URL = Bundle.main.bundleURL) -> Bool {
        let parent = application.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
        return embeddedEngineFolder(in: studioBundle).resolvingSymlinksInPath().standardizedFileURL.path == parent
    }

    static func contains(_ application: URL, in studioBundle: URL = Bundle.main.bundleURL) -> Bool {
        let parent = application.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path
        return engineFolders(in: studioBundle).contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == parent }
    }

    private static func embeddedEngineFolder(in studioBundle: URL) -> URL {
        studioBundle.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
    }

    static func localCopy(of application: URL, for engine: ModernEngine, named vendorName: String? = nil,
                          cacheDirectory: URL? = nil) throws -> URL {
        let files = FileManager.default
        let cache = try cacheDirectory ?? files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        guard let sourceExecutable = ModernLauncher.executable(in: application, for: engine) else {
            throw ModernLaunchError.emulatorNotFound(engine)
        }
        let sealPath = "Contents/_CodeSignature/CodeResources"
        let seal = try Data(contentsOf: application.appending(path: sealPath))
        // CodeResources seals resources. Repacking the same resources with a repaired executable
        // can leave CodeResources unchanged, so fingerprint both before reusing a cached bundle.
        let executableHash = SHA256.hash(data: try Data(contentsOf: sourceExecutable, options: .mappedIfSafe))
        let digest = SHA256.hash(data: seal + Data((vendorName ?? "").utf8) + Data(executableHash))
            .map { String(format: "%02x", $0) }.joined()
        let engineCache = cache.appending(path: "Handheld Studio/\(engine.name)/\(digest)", directoryHint: .isDirectory)
        let installed = engineCache.appending(path: vendorName ?? application.lastPathComponent, directoryHint: .isDirectory)

        try files.createDirectory(at: engineCache, withIntermediateDirectories: true)
        if !files.fileExists(atPath: installed.path) {
            let staging = engineCache.appending(path: "staging-\(UUID().uuidString).app", directoryHint: .isDirectory)
            defer { try? files.removeItem(at: staging) }
            try files.copyItem(at: application, to: staging)
            do { try files.moveItem(at: staging, to: installed) }
            catch CocoaError.fileWriteFileExists { }
        }
        guard try Data(contentsOf: installed.appending(path: sealPath)) == seal,
              let cachedExecutable = ModernLauncher.executable(in: installed, for: engine),
              SHA256.hash(data: try Data(contentsOf: cachedExecutable, options: .mappedIfSafe)) == executableHash else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return installed
    }
}

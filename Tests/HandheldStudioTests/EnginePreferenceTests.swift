import Darwin
import Foundation
import Testing
@testable import ModernPlatforms
@testable import HandheldStudio

@Test @MainActor
func reportsTheAbnormalExitOfASwitchGameAfterLaunch() async throws {
    let fixture = try EngineLayoutFixture()
    let engine = try fixture.engine(.eden, named: "Launch Monitor Eden.app", from: fixture.root)
    let executable = engine.appending(path: "Contents/MacOS/eden")
    let release = URL(fileURLWithPath: executable.path + ".release")
    defer {
        try? Data().write(to: release)
        fixture.remove()
    }
    let game = fixture.root.appending(path: "Launch Monitor.nro")
    try Data([1]).write(to: game)
    let script = """
        #!/bin/sh
        remaining=200
        while [ ! -f "$0.release" ] && [ "$remaining" -gt 0 ]; do
            sleep 0.02
            remaining=$((remaining - 1))
        done
        exit 37

        """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

    var received: [ModernLaunchError] = []
    try await ModernLauncher.launch(game, on: .eden, using: engine, onSwitchFailure: { received.append($0) })
    #expect(received.isEmpty)
    try Data().write(to: release)
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while received.isEmpty, clock.now < deadline {
        try await Task.sleep(for: .milliseconds(15))
    }

    let failure = try #require(received.first)
    #expect(received.count == 1)
    guard case .switchEngineFailed(.eden, status: 37, signaled: false) = failure else {
        Issue.record("Expected the exact child exit from the launched Switch engine.")
        return
    }
}

@Test
func switchExitClassificationSeparatesFatalSignalsFromNormalClose() {
    #expect(ModernLauncher.switchFailure(.eden, status: 0, reason: .exit) == nil)
    #expect(ModernLauncher.switchFailure(.ryubing, status: SIGTERM, reason: .uncaughtSignal) == nil)
    let crash = ModernLauncher.switchFailure(.eden, status: SIGABRT, reason: .uncaughtSignal)
    guard case .switchEngineFailed(.eden, status: SIGABRT, signaled: true)? = crash else {
        Issue.record("Expected a fatal process signal to be reported with its signal number.")
        return
    }
}

@Test
func mainEngineDiscoveryPreservesOverridesAndRelocatesEmbeddedEngines() throws {
    let fixture = try EngineLayoutFixture()
    defer { fixture.remove() }
    let embedded = try fixture.engine(.eden, named: "eden.app", from: fixture.helpers)
    let sibling = try fixture.engine(.eden, named: "eden.app", from: fixture.siblings)
    let support = try fixture.engine(.eden, named: "eden.app", from: fixture.support.appending(path: "Handheld Studio/Engines"))
    let user = try fixture.engine(.eden, named: "eden.app", from: fixture.userApplications)
    let configured = try fixture.engine(.eden, named: "Configured Eden.app", from: fixture.root)
    let caller = try fixture.engine(.eden, named: "Caller Eden.app", from: fixture.root)
    let env = ["HANDHELD_STUDIO_EDEN_APP": configured.path]

    #expect(fixture.find(.eden, override: caller, environment: env) == caller)
    #expect(fixture.find(.eden, environment: env) == configured)
    #expect(fixture.find(.eden) == support)
    #expect(BundledEngineCache.contains(embedded, in: fixture.studio))
    #expect(BundledEngineCache.contains(sibling, in: fixture.studio))
    #expect(!BundledEngineCache.contains(configured, in: fixture.studio))
    let bundledRyubing = try fixture.engine(.ryubing, named: "Ryujinx.app", from: fixture.helpers)
    let siblingRyubing = try fixture.engine(.ryubing, named: "Ryujinx.app", from: fixture.siblings)
    let arguments = ["--root-data-dir", "/tmp/isolated"]
    #expect(ModernLauncher.protectedArguments(arguments, for: .ryubing, application: bundledRyubing,
                                               studioBundle: fixture.studio) == ["--hide-updates"] + arguments)
    #expect(ModernLauncher.protectedArguments(arguments, for: .ryubing, application: siblingRyubing,
                                               studioBundle: fixture.studio) == arguments)
    let standalone = ["--no-gui", "--use-main-config"] + arguments + ["/tmp/2048.nro"]
    #expect(ModernLauncher.protectedArguments(standalone, for: .ryubing, application: bundledRyubing,
                                               studioBundle: fixture.studio) == standalone)
    #expect(ModernLauncher.protectedArguments(arguments, for: .eden, application: embedded,
                                               studioBundle: fixture.studio) == arguments)

    try FileManager.default.removeItem(at: support)
    #expect(fixture.find(.eden) == sibling)
    let relocated = fixture.root.appending(path: "New Location/Portable Studio.app", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: relocated.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: fixture.studio, to: relocated)
    let relocatedEngine = relocated.appending(path: "Contents/Helpers/eden.app", directoryHint: .isDirectory)
    #expect(fixture.find(.eden, studio: relocated) == relocatedEngine)
    #expect(BundledEngineCache.contains(relocatedEngine, in: relocated))
    #expect(!BundledEngineCache.contains(sibling, in: relocated))
    #expect(fixture.find(.eden, studio: relocated, override: fixture.root.appending(path: "Missing.app")) == nil)
    try FileManager.default.removeItem(at: relocatedEngine)
    #expect(fixture.find(.eden, studio: relocated) == user)
}

@Test @MainActor
func dedicatedEnginesKeepLegacyPrecedenceAndFindTheirEmbeddedCompanions() throws {
    let fixture = try EngineLayoutFixture()
    defer { fixture.remove() }
    let bundledAzahar = try fixture.engine(.azahar, named: AzaharCompatibility.bundleName,
                                           from: fixture.helpers, version: AzaharCompatibility.version)
    let legacyAzahar = try fixture.engine(.azahar, named: AzaharCompatibility.bundleName,
                                         from: fixture.siblings, version: AzaharCompatibility.version)
    let bundledLocal = try fixture.engine(.eden, named: "Eden Local.app", from: fixture.helpers, minimum: "27.2.1")
    let legacyLocal = try fixture.engine(.eden, named: "Eden Local.app", from: fixture.siblings, minimum: "27.2.1")
    let override = try fixture.engine(.eden, named: "Custom Local.app", from: fixture.root, minimum: "27.2.1")
    let host = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
    #expect(AzaharCompatibility.application(in: fixture.studio) == legacyAzahar)
    #expect(LocalWirelessSession.edenCompanion(in: fixture.studio, environment: [:], host: host) == legacyLocal)
    #expect(LocalWirelessSession.edenCompanion(in: fixture.studio,
                                               environment: ["HANDHELD_STUDIO_EDEN_LINK_APP": override.path],
                                               host: host) == override)
    #if arch(arm64)
    let bundledGraphics = try fixture.engine(.eden, named: "Eden Graphics.app", from: fixture.helpers, minimum: "27.2.1")
    let legacyGraphics = try fixture.engine(.eden, named: "Eden Graphics.app", from: fixture.siblings, minimum: "27.2.1")
    #expect(ModernLauncher.edenGraphicsApplication(in: fixture.studio, host: host) == legacyGraphics)
    #endif

    try FileManager.default.removeItem(at: fixture.siblings)
    #expect(AzaharCompatibility.application(in: fixture.studio) == bundledAzahar)
    #expect(LocalWirelessSession.edenCompanion(in: fixture.studio, environment: [:], host: host) == bundledLocal)
    let oldHost = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
    #expect(LocalWirelessSession.edenCompanion(in: fixture.studio, environment: [:], host: oldHost) == nil)
    #if arch(arm64)
    #expect(ModernLauncher.edenGraphicsApplication(in: fixture.studio, host: host) == bundledGraphics)
    #expect(ModernLauncher.edenGraphicsApplication(in: fixture.studio, host: oldHost) == nil)
    #endif
}

private struct EngineLayoutFixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "EngineLayout-\(UUID())")
    var studio: URL { root.appending(path: "Handheld Studio.app", directoryHint: .isDirectory) }
    var helpers: URL { studio.appending(path: "Contents/Helpers", directoryHint: .isDirectory) }
    var siblings: URL { root.appending(path: "Engines", directoryHint: .isDirectory) }
    var support: URL { root.appending(path: "Application Support", directoryHint: .isDirectory) }
    var userApplications: URL { root.appending(path: "Applications", directoryHint: .isDirectory) }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func find(_ engine: ModernEngine, studio: URL? = nil, override: URL? = nil,
              environment: [String: String] = [:],
              host: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL? {
        ModernLauncher.installedApplication(for: engine, override: override, studioBundle: studio ?? self.studio,
                                            environment: environment, applicationSupport: support,
                                            applicationFolders: [userApplications], host: host)
    }

    func engine(_ engine: ModernEngine, named name: String, from directory: URL,
                version: String = "1.0", minimum: String = "14.0", exitFix: Bool = false) throws -> URL {
        let files = FileManager.default
        let app = directory.appending(path: name, directoryHint: .isDirectory)
        let executable = switch engine {
        case .eden: "eden"
        case .azahar: "azahar"
        case .ryubing: "Ryujinx"
        case .melonDS: "melonDS"
        }
        let binary = app.appending(path: "Contents/MacOS/\(executable)")
        try files.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        var metadata: [String: Any] = [
            "CFBundleExecutable": executable,
            "CFBundleIdentifier": "app.handheldstudio.test.\(UUID())",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
            "LSMinimumSystemVersion": minimum
        ]
        if exitFix {
            metadata["HandheldStudioEdenExitFix"] = true
            metadata["HandheldStudioEdenQtExitFix"] = true
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try plist.write(to: app.appending(path: "Contents/Info.plist"))
        return app
    }
}

#if arch(arm64)
@Test
func bundledEdenExitFixHonorsMacOSAndTheConfiguredEngineLocation() throws {
    let fixture = try EngineLayoutFixture()
    defer { fixture.remove() }
    let stock = try fixture.engine(.eden, named: "eden.app", from: fixture.helpers)
    let repaired = try fixture.engine(.eden, named: "Eden Exit Fix.app", from: fixture.helpers,
                                      minimum: "27.2", exitFix: true)
    let minimum = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
    let older = OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 0)
    #expect(fixture.find(.eden, host: minimum) == repaired)
    #expect(fixture.find(.eden, host: older) == stock)
    #expect(fixture.find(.eden, override: stock, host: minimum) == stock)
    #expect(fixture.find(.eden, environment: ["HANDHELD_STUDIO_EDEN_APP": stock.path], host: minimum) == stock)

    let adjacent = try fixture.engine(.eden, named: "eden.app", from: fixture.siblings)
    _ = try fixture.engine(.eden, named: "Eden Exit Fix.app", from: fixture.siblings, minimum: "27.2")
    let portable = fixture.siblings.appending(path: "user", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: portable, withIntermediateDirectories: true)
    #expect(fixture.find(.eden, host: minimum) == adjacent)
    #expect(SwitchSystemProfile(engine: .eden, application: adjacent)?.directory == portable)

    let support = try fixture.engine(.eden, named: "eden.app", from: fixture.support.appending(path: "Handheld Studio/Engines"))
    #expect(fixture.find(.eden, host: minimum) == support)
}

@Test
func bundledEdenGraphicsIsAvailableOnlyOnItsSupportedMacOSVersions() throws {
    let files = FileManager.default
    let engines = files.temporaryDirectory.appending(path: "EdenGraphicsEngine-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: engines) }
    let app = engines.appending(path: "Eden Graphics.app", directoryHint: .isDirectory)
    let binary = app.appending(path: "Contents/MacOS/eden")
    let minimum = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
    #expect(SwitchSystemProfile.bundledEdenGraphics(in: engines, host: minimum) == nil)

    try files.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: binary)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    let plist = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleExecutable": "eden",
        "CFBundleIdentifier": "app.handheldstudio.eden-graphics-test",
        "CFBundlePackageType": "APPL",
        "LSMinimumSystemVersion": "27.2.1"
    ], format: .xml, options: 0)
    try plist.write(to: app.appending(path: "Contents/Info.plist"))

    let belowMinimum = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
    #expect(SwitchSystemProfile.bundledEdenGraphics(in: engines, host: belowMinimum) == nil)
    #expect(SwitchSystemProfile.bundledEdenGraphics(in: engines, host: minimum)?.path == app.path)
}
#endif

@Test
func engineCacheSeparatesBuildsWithTheSameResourceSeal() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "BundledEngineCache-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let cache = root.appending(path: "Cache", directoryHint: .isDirectory)
    let resourceSeal = Data("same signed resources".utf8)
    let executablePath = "Contents/MacOS/eden"
    let sealPath = "Contents/_CodeSignature/CodeResources"

    func bundle(_ parent: String, contents: Data) throws -> URL {
        let bundle = root.appending(path: "\(parent)/eden.app", directoryHint: .isDirectory)
        let executable = bundle.appending(path: executablePath)
        let seal = bundle.appending(path: sealPath)
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: seal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: executable)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try resourceSeal.write(to: seal)
        return bundle
    }

    let original = Data("#!/bin/sh\nexit 1\n".utf8)
    let repaired = Data("#!/bin/sh\nexit 0\n".utf8)
    let vendor = try bundle("original", contents: original)
    let update = try bundle("repaired", contents: repaired)
    let oldCopy = try BundledEngineCache.localCopy(of: vendor, for: .eden, named: "eden.app", cacheDirectory: cache)
    let newCopy = try BundledEngineCache.localCopy(of: update, for: .eden, named: "eden.app", cacheDirectory: cache)
    #expect(oldCopy != newCopy)
    #expect(try Data(contentsOf: oldCopy.appending(path: executablePath)) == original)
    #expect(try Data(contentsOf: newCopy.appending(path: executablePath)) == repaired)
}

@Test @MainActor
func dsInterpreterChoiceIsSavedForOnlyOneGame() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "DSInterpreterTest-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let firstFile = folder.appending(path: "First.nds")
    let otherFile = folder.appending(path: "Other.nds")
    try Data([0]).write(to: firstFile)
    try Data([0]).write(to: otherFile)

    let paths = StudioPaths(data: folder)
    let library = Library(paths: paths)
    let selected = try #require(try library.insert([firstFile]))
    let other = try #require(try library.insert([otherFile]))
    try library.setDSInterpreter(true, for: selected)
    _ = try library.insert([firstFile])
    let reopened = Library(paths: paths)
    #expect(reopened.games.first { $0.id == selected.id }?.preferredDSInterpreter == true)
    #expect(reopened.games.first { $0.id == other.id }?.preferredDSInterpreter == nil)
    try reopened.setDSInterpreter(false, for: selected)
    #expect(Library(paths: paths).games.first { $0.id == selected.id }?.preferredDSInterpreter == nil)
}

@Test @MainActor
func switchEngineChoiceStaysWithTheSelectedGame() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SwitchEngineTest-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let homebrew = folder.appending(path: "homebrew.nro")
    let cartridge = folder.appending(path: "cartridge.xci")
    for rom in [homebrew, cartridge] { try Data([0]).write(to: rom) }

    let paths = StudioPaths(data: folder)
    let library = Library(paths: paths)
    let first = try #require(try library.insert([homebrew]))
    let second = try #require(try library.insert([cartridge]))
    #expect(first.switchEngine == .eden && second.switchEngine == .eden)
    try library.setSwitchEngine(.ryubing, for: first)
    _ = try library.insert([homebrew])

    let reopened = Library(paths: paths)
    #expect(reopened.games.first(where: { $0.id == first.id })?.switchEngine == .ryubing)
    #expect(reopened.games.first(where: { $0.id == second.id })?.switchEngine == .eden)

    let profile = folder.appending(path: "Profile")
    #expect(try ModernLauncher.launchArguments(for: first.url, engine: .ryubing, profile: profile) == [
        "--no-gui", "--use-main-config", "--profile", "RyuPlayer", "--root-data-dir", profile.path, first.url.path
    ])
    #expect(try ModernLauncher.launchArguments(for: first.url, engine: .ryubing, profile: profile,
                                               switchRenderScale: .triple) == [
        "--no-gui", "--use-main-config", "--profile", "RyuPlayer", "--resolution-scale", "3",
        "--root-data-dir", profile.path, first.url.path
    ])
    #expect(try ModernLauncher.launchArguments(for: second.url, engine: .ryubing) == [second.url.path])
    #expect(try ModernLauncher.launchArguments(for: second.url, engine: .eden) == ["-g", second.url.path])
}

@Test @MainActor
func switchRenderScaleStaysWithTheGameAndSelectedEngine() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "SwitchRenderScale-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = StudioPaths(data: directory)
    let firstROM = directory.appending(path: "First.nro")
    let secondROM = directory.appending(path: "Second.xci")
    for rom in [firstROM, secondROM] { try Data([0]).write(to: rom) }
    let library = Library(paths: paths)
    let first = try #require(try library.insert([firstROM]))
    let second = try #require(try library.insert([secondROM]))
    #expect(first.switchRenderScale(for: .eden) == nil)
    try library.setSwitchRenderScale(.triple, for: first, on: .eden)
    try library.setSwitchRenderScale(.native, for: first, on: .ryubing)
    try library.setSwitchEngine(.ryubing, for: first)
    try library.setSwitchRenderScale(.quadruple, for: second, on: .eden)
    _ = try library.insert([firstROM])

    let reopened = Library(paths: paths)
    let settings = try #require(reopened.games.first { $0.id == first.id })
    #expect(settings.switchEngine == .ryubing)
    #expect(settings.switchRenderScale(for: .eden) == .triple)
    #expect(settings.switchRenderScale(for: .ryubing) == .native)
    try reopened.setSwitchRenderScale(nil, for: settings, on: .eden)
    let reset = Library(paths: paths)
    let resetGame = try #require(reset.games.first { $0.id == first.id })
    let other = try #require(reset.games.first { $0.id == second.id })
    #expect(resetGame.switchRenderScale(for: .eden) == nil)
    #expect(resetGame.switchRenderScale(for: .ryubing) == .native)
    #expect(other.switchRenderScale(for: .eden) == .quadruple)
    #expect(other.switchRenderScale(for: .ryubing) == nil)
}

@Test @MainActor
func edenMotionModeSurvivesReimportAndKeepsOlderEntriesReadable() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "EdenMotionController-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = StudioPaths(data: directory)
    let firstROM = directory.appending(path: "First.nro")
    let secondROM = directory.appending(path: "Second.xci")
    for rom in [firstROM, secondROM] { try Data([0]).write(to: rom) }
    let firstID = UUID()
    let secondID = UUID()
    let entries: [[String: Any]] = [
        ["id": firstID.uuidString, "url": firstROM.absoluteString, "platform": "switchConsole"],
        ["id": secondID.uuidString, "url": secondROM.absoluteString, "platform": "switchConsole",
         "preferredEdenMotionControllerType": 99]
    ]
    try JSONSerialization.data(withJSONObject: entries).write(to: paths.library)

    let library = Library(paths: paths)
    let first = try #require(library.games.first { $0.id == firstID })
    let second = try #require(library.games.first { $0.id == secondID })
    #expect(first.preferredEdenMotionController == nil)
    #expect(second.preferredEdenMotionController == nil)
    try library.setEdenMotionMode(.controller(.joyConLeft), for: first)
    try library.setEdenMotionMode(.controller(.handheld), for: second)
    try library.setSwitchEngine(.ryubing, for: first)
    _ = try library.insert([firstROM])

    let reopened = Library(paths: paths)
    let saved = try #require(reopened.games.first { $0.id == firstID })
    #expect(saved.switchEngine == .ryubing)
    #expect(saved.preferredEdenMotionController == .joyConLeft)
    #expect(reopened.games.first { $0.id == secondID }?.preferredEdenMotionController == .handheld)
    try reopened.setEdenMotionMode(.supportPlay, for: saved)
    let resumed = Library(paths: paths)
    let pair = try #require(resumed.games.first { $0.id == firstID })
    #expect(pair.edenMotionMode == .supportPlay)
    #expect(pair.preferredEdenMotionControllerType == nil)
    #expect(resumed.games.first { $0.id == secondID }?.edenMotionMode == .controller(.handheld))
    try resumed.setEdenMotionMode(.controller(.pokeBallPlus), for: pair)
    let palmaLibrary = Library(paths: paths)
    let palma = try #require(palmaLibrary.games.first { $0.id == firstID })
    #expect(palma.edenMotionMode == .controller(.pokeBallPlus))
    #expect(palma.preferredEdenMotionControllerType == 6)
    #expect(palma.preferredEdenSupportPlay == nil)
    try palmaLibrary.setEdenMotionMode(.controller(.joyConRight), for: palma)
    let restored = Library(paths: paths)
    let solo = try #require(restored.games.first { $0.id == firstID })
    #expect(solo.edenMotionMode == .controller(.joyConRight))
    #expect(solo.preferredEdenSupportPlay == nil)
    try restored.setEdenMotionMode(nil, for: solo)
    let reset = Library(paths: paths)
    #expect(reset.games.first { $0.id == firstID }?.preferredEdenMotionControllerType == nil)
    #expect(reset.games.first { $0.id == secondID }?.preferredEdenMotionController == .handheld)
}

@Test @MainActor
func threeDSLaunchChoiceSurvivesReimportAndLeavesOlderRecordsAtAutomatic() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "3DSLaunchTest-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let paths = StudioPaths(data: folder)
    let files = ["Test.3dsx", "Another.cci", "Package.cia"]
        .map { folder.appending(path: $0) }
    for file in files { try Data([0]).write(to: file) }
    let oldID = UUID()
    let canonical = files[0].resolvingSymlinksInPath()
    let alternatePath = canonical.path.hasPrefix("/private/") ? String(canonical.path.dropFirst(8)) : "/private" + canonical.path
    let alias = URL(fileURLWithPath: alternatePath)
    #expect(alias.resolvingSymlinksInPath() == canonical)
    let oldEntry = [["id": oldID.uuidString, "url": alias.absoluteString, "platform": "threeDS"]]
    try JSONSerialization.data(withJSONObject: oldEntry).write(to: paths.library)
    let library = Library(paths: paths)
    let original = try #require(library.games.first)
    #expect(original.id == oldID && original.threeDSLaunchMode == .automatic)
    let second = try #require(try library.insert([files[1]]))
    let package = try #require(try library.insert([files[2]]))
    try library.setThreeDSLaunchMode(.compatibility, for: original)
    try library.setThreeDSLaunchMode(.standalone, for: second)
    try library.setThreeDSLaunchMode(.compatibility, for: package)
    _ = try library.insert([files[0]])
    let reopened = Library(paths: paths)
    #expect(reopened.games.count == 3)
    #expect(reopened.games.first { $0.id == original.id }?.threeDSLaunchMode == .compatibility)
    #expect(reopened.games.first { $0.id == second.id }?.threeDSLaunchMode == .standalone)
    #expect(reopened.games.first { $0.id == package.id }?.threeDSLaunchMode == .automatic)
}

@Test
func azaharCompatibilitySeedsVulkanAndKeepsExistingSettings() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "AzaharProfileTest-\(UUID())")
        .resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appending(path: "Engines/Azahar.app")
    let profile = folder.appending(path: "Profile")
    let env = try AzaharCompatibility.environment(profile: profile, application: bundle)
    #expect(env["XDG_DATA_HOME"] == profile.appending(path: "data").path)
    #expect(env["XDG_CONFIG_HOME"] == profile.appending(path: "config").path)
    #expect(env["XDG_CACHE_HOME"] == profile.appending(path: "cache").path)
    let config = profile.appending(path: "config/azahar-emu/qt-config.ini")
    #expect(try String(contentsOf: config, encoding: .utf8).contains("graphics_api=2"))
    let modified = Data("[Renderer]\ngraphics_api=0\n".utf8)
    try modified.write(to: config)
    _ = try AzaharCompatibility.environment(profile: profile, application: bundle)
    #expect(try Data(contentsOf: config) == modified)
    let portableProfile = bundle.deletingLastPathComponent().appending(path: "user")
    try FileManager.default.createDirectory(at: portableProfile, withIntermediateDirectories: true)
    #expect(throws: ModernLaunchError.self) {
        try AzaharCompatibility.environment(profile: profile, application: bundle)
    }
}

@Test
func azaharLauncherFindsTheNativeXDGAndPortableConfigurationDirectories() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "AzaharDirectories-\(UUID())")
        .resolvingSymlinksInPath()
    defer { try? files.removeItem(at: folder) }
    let application = folder.appending(path: "Apps/Azahar.app", directoryHint: .isDirectory)
    let home = folder.appending(path: "Home", directoryHint: .isDirectory)
    let standalone = try AzaharSDCard.standaloneDirectories(application: application, home: home)
    #expect(standalone.config.path == home.appending(path: "Library/Application Support/Azahar/config").path)

    let configuration = folder.appending(path: "Custom Config", directoryHint: .isDirectory)
    let data = folder.appending(path: "Custom Data", directoryHint: .isDirectory)
    let values = ["XDG_CONFIG_HOME": configuration.path, "XDG_DATA_HOME": data.path]
    let dataProfile = data.appending(path: "azahar-emu", directoryHint: .isDirectory)
    try files.createDirectory(at: dataProfile, withIntermediateDirectories: true)
    let xdg = try AzaharSDCard.standaloneDirectories(application: application, home: home, environment: values)
    #expect(xdg.data.path == dataProfile.path)
    #expect(xdg.config.path == configuration.appending(path: "azahar-emu").path)

    let portable = application.deletingLastPathComponent().appending(path: "user", directoryHint: .isDirectory)
    try files.createDirectory(at: portable, withIntermediateDirectories: true)
    let portableDirectories = try AzaharSDCard.standaloneDirectories(application: application, home: home,
                                                                    environment: values)
    #expect(portableDirectories.config.path == portable.appending(path: "config").path)
}

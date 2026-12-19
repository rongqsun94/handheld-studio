import Foundation
import ModernPlatforms
import RetroBridge
import Testing
@testable import HandheldStudio

@Test
func threeDSSaveCopyKeepsTitleScopeAndBacksUpOverwrittenData() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "ThreeDSSaveTest-\(UUID())")
        .resolvingSymlinksInPath()
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let paths = StudioPaths(data: root)

    let fixture = root.appending(path: "original.cxi")
    var header = Data(repeating: 0, count: 0x200)
    header.replaceSubrange(0x100..<0x104, with: "NCCH".utf8)
    header.replaceSubrange(0x118..<0x120, with: [0x00, 0xa1, 0x57, 0x0f, 0x00, 0x00, 0x04, 0x00])
    try header.write(to: fixture)
    let game = Game(id: UUID(), url: fixture, platform: .threeDS)
    let save = try #require(ThreeDSSave(game: game))
    #expect(save.titleID == "000400000f57a100")

    let oldGame = Game(id: UUID(), url: fixture, platform: .threeDS)
    let strandedCard = paths.azaharBuiltInSDCard(for: oldGame)
    let targetCard = paths.azaharBuiltInSDCard(for: game)
    let originalArchive = save.archiveDirectory(on: strandedCard)
    let targetArchive = save.archiveDirectory(on: targetCard)
    let sourceMetadata = originalArchive.deletingLastPathComponent().appending(path: "00000001.metadata")
    let targetMetadata = targetArchive.deletingLastPathComponent().appending(path: "00000001.metadata")
    for archive in [originalArchive, targetArchive] { try files.createDirectory(at: archive, withIntermediateDirectories: true) }
    try Data([5]).write(to: originalArchive.appending(path: "main"))
    try Data([2]).write(to: targetArchive.appending(path: "main"))
    let originalFormat = Data(repeating: 0x16, count: 16)
    try originalFormat.write(to: sourceMetadata)
    try Data(repeating: 0x03, count: 16).write(to: targetMetadata)
    let untouched = targetArchive.deletingLastPathComponent().appending(path: "unrelated.bin")
    try Data([0x88]).write(to: untouched)
    let recoverable = save.otherBuiltInCards(for: game, paths: paths).map { $0.resolvingSymlinksInPath().path }
    #expect(recoverable == [strandedCard.resolvingSymlinksInPath().path])

    let backups = root.appending(path: "Backups")
    func copy(from source: URL, to target: URL) throws -> URL? {
        try save.copy(from: source, to: target, backups: backups, savesDirectory: paths.gameSavesDirectory)
    }
    do {
        let inUse = try SaveProfileAccess(paths.gameDirectory(game))
        defer { withExtendedLifetime(inUse) {} }
        #expect(throws: StudioError.self) { try copy(from: strandedCard, to: targetCard) }
        #expect(try Data(contentsOf: targetArchive.appending(path: "main")) == Data([2]))
    }
    let previous = try #require(try copy(from: strandedCard, to: targetCard))
    let incomplete = backups.appending(path: "\(save.titleID)-incomplete")
    try files.createDirectory(at: save.archiveDirectory(on: incomplete), withIntermediateDirectories: true)
    try files.createSymbolicLink(at: backups.appending(path: "\(save.titleID)-redirect"), withDestinationURL: previous)
    #expect(save.backupCards(in: backups).map { $0.resolvingSymlinksInPath().path } ==
            [previous.resolvingSymlinksInPath().path])
    let previousArchive = save.archiveDirectory(on: previous)
    #expect(try Data(contentsOf: previousArchive.appending(path: "main")) == Data([2]))
    #expect(try Data(contentsOf: targetArchive.appending(path: "main")) == Data([5]))
    #expect(try Data(contentsOf: originalArchive.appending(path: "main")) == Data([5]))
    #expect(try Data(contentsOf: targetMetadata) == originalFormat)
    #expect(try Data(contentsOf: untouched) == Data([0x88]))

    let emptyCard = root.appending(path: "new SD card")
    try files.createSymbolicLink(at: originalArchive.appending(path: "invalid"), withDestinationURL: fixture)
    #expect(throws: StudioError.self) { try copy(from: strandedCard, to: emptyCard) }
    #expect(!files.fileExists(atPath: emptyCard.path))
    try files.removeItem(at: originalArchive.appending(path: "invalid"))
    let emptyArchive = save.archiveDirectory(on: emptyCard)
    try files.createDirectory(at: emptyArchive, withIntermediateDirectories: true)
    try originalFormat.write(to: emptyArchive.deletingLastPathComponent().appending(path: "00000001.metadata"))
    #expect(try copy(from: previous, to: emptyCard) == nil)
    #expect(try Data(contentsOf: save.archiveDirectory(on: emptyCard).appending(path: "main")) == Data([2]))
    #expect(throws: StudioError.self) { try copy(from: targetCard, to: targetCard) }

    try files.removeItem(at: sourceMetadata)
    _ = try copy(from: strandedCard, to: targetCard)
    #expect(try Data(contentsOf: targetMetadata) == originalFormat)
    let unformattedCard = root.appending(path: "unformatted")
    #expect(throws: StudioError.self) { try copy(from: strandedCard, to: unformattedCard) }
    #expect(!files.fileExists(atPath: unformattedCard.path))
}

@Test
func azaharStandaloneSaveRoutingPreservesDefaultsAndHonorsNativeStorageSettings() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "AzaharSaveRouting-\(UUID())").resolvingSymlinksInPath()
    defer { try? files.removeItem(at: root) }
    let home = root.appending(path: "Home")
    let application = root.appending(path: "Applications/Azahar.app")
    let defaultCard = home.appending(path: "Library/Application Support/Azahar/sdmc")
    #expect(try AzaharSDCard.standalone(application: application, home: home, environment: [:]).path == defaultCard.path)
    #expect(!files.fileExists(atPath: defaultCard.path))

    let xdgData = root.appending(path: "XDG Data")
    let xdgConfig = root.appending(path: "XDG Config")
    let environment = ["XDG_DATA_HOME": xdgData.path, "XDG_CONFIG_HOME": xdgConfig.path, "HOME": "/unrelated"]
    let xdgCard = xdgData.appending(path: "azahar-emu/sdmc")
    try files.createDirectory(at: xdgCard, withIntermediateDirectories: true)
    let config = xdgConfig.appending(path: "azahar-emu/qt-config.ini")
    try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    #expect(try AzaharSDCard.standalone(application: application, home: home, environment: environment).path == xdgCard.path)

    let custom = root.appending(path: "Custom SD Card")
    let alias = root.appending(path: "SD Card Link")
    try files.createDirectory(at: custom, withIntermediateDirectories: true)
    try files.createSymbolicLink(at: alias, withDestinationURL: custom)
    func configure(_ text: String) throws { try Data(text.utf8).write(to: config, options: .atomic) }
    let settings = "[Data%20Storage]\nuse_custom_storage=true\nsdmc_directory=\"\(alias.path)\"\n"
    try configure(settings)
    #expect(try AzaharSDCard.standalone(application: application, home: home, environment: environment).path == custom.path)
    try configure(settings + "use_virtual_sd=false\n")
    #expect(throws: AzaharSDCard.Issue.virtualSDDisabled) {
        try AzaharSDCard.standalone(application: application, home: home, environment: environment)
    }
    try configure(settings + "use_virtual_sd=false\nuse_virtual_sd\\default=true\nsdmc_directory\\default=true\n")
    #expect(try AzaharSDCard.standalone(application: application, home: home, environment: environment).path == xdgCard.path)
    try configure("[Data Storage]\nuse_custom_storage=true\nsdmc_directory=\(root.appending(path: "Missing").path)\n")
    #expect(throws: AzaharSDCard.Issue.customLocation) {
        try AzaharSDCard.standalone(application: application, home: home, environment: environment)
    }

    let portable = application.deletingLastPathComponent().appending(path: "user")
    try files.createDirectory(at: portable, withIntermediateDirectories: true)
    #expect(try AzaharSDCard.standalone(application: application, home: home, environment: environment).path ==
            portable.appending(path: "sdmc").path)
}

private let originalThreeDSSaveGuest = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-save-fixture/counter.cci")

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: originalThreeDSSaveGuest.path))) @MainActor
    func azaharStandaloneAndTwoManualEndpointsColdBootTheOriginalSaveGuest() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "AzaharSaveGuestRouting-\(UUID())").resolvingSymlinksInPath()
        defer { try? files.removeItem(at: root) }
        let paths = StudioPaths(data: root.appending(path: "Studio"))
        let library = Library(paths: paths)
        let game = try #require(try library.insert([originalThreeDSSaveGuest]))
        let save = try #require(ThreeDSSave(game: game))
        let core = try #require(paths.enhancedCore(for: .threeDS))
        let builtInRoot = paths.gameDirectory(game)
        let standaloneRoot = root.appending(path: "Standalone Save Profile")
        let manualRoot = root.appending(path: "Manual Save Profile")
        let system = root.appending(path: "System")
        for folder in [builtInRoot, standaloneRoot, manualRoot, system] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        func coldBoot(_ directory: URL, expected: UInt8, increment: Bool = false) throws {
            var error = [CChar](repeating: 0, count: 1024)
            let session = try #require(rb_create(core.path, game.url.path, system.path, directory.path, &error, error.count),
                                      Comment(rawValue: String(cString: error)))
            defer { rb_destroy(session) }
            func run(_ frames: Int) throws {
                for _ in 0..<frames { try #require(rb_run(session)) }
            }
            func check(_ counter: UInt8) throws {
                let frame = rb_frame(session)
                try #require(frame.width == 400 && frame.height == 480)
                let pixels = try #require(frame.pixels)
                let center = pixels.advanced(by: 360 * frame.stride + 200 * 4)
                #expect([center[0], center[1], center[2]] == [32, counter, 160])
            }
            try run(90)
            try check(expected)
            if increment {
                rb_set_input(session, 1 << 8, 0, 0, false)
                try run(3)
                rb_set_input(session, 0, 0, 0, false)
                try run(45)
                try check(expected + 1)
            }
        }

        try coldBoot(builtInRoot, expected: 0, increment: true)
        try coldBoot(standaloneRoot, expected: 0)
        try coldBoot(manualRoot, expected: 0)
        let builtIn = paths.azaharBuiltInSDCard(for: game)
        let counterOne = try Data(contentsOf: save.archiveDirectory(on: builtIn).appending(path: "profile/Counter.bin"))
        let standaloneCard = standaloneRoot.appending(path: "Azahar/sdmc")
        let manualCard = manualRoot.appending(path: "Azahar/sdmc")
        let home = root.appending(path: "Primary Azahar Home")
        let app = root.appending(path: "Applications/Azahar.app")
        let config = home.appending(path: "Library/Application Support/Azahar/config/qt-config.ini")
        try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[Data%20Storage]\nuse_custom_storage=true\nsdmc_directory=\"\(standaloneCard.path)\"\n".utf8)
            .write(to: config)

        let native = try AzaharSDCard.standalone(application: app, home: home, environment: [:])
        #expect(native.path == standaloneCard.path)
        let backups = root.appending(path: "Backups")
        _ = try save.copy(from: builtIn, to: native, backups: backups, savesDirectory: paths.gameSavesDirectory)
        try coldBoot(standaloneRoot, expected: 1, increment: true)
        try coldBoot(builtInRoot, expected: 1)

        let linked = root.appending(path: "Alias to the standalone card")
        try files.createSymbolicLink(at: linked, withDestinationURL: standaloneCard)
        let coordinator = StudioCoordinator(library: library, runtime: Runtime(paths: paths),
                                            switchMotion: SwitchMotionSession(), engineOverride: { _ in app })
        let choices = try await coordinator.discoverThreeDSSaves(for: game)
        #expect(choices.archive.titleID == save.titleID)
        #expect(choices.backups.isEmpty)
        await #expect(throws: StudioError.self) {
            _ = try await coordinator.copyThreeDSSave(for: game, choices: choices, from: .manual, to: .manual,
                                                       manualSource: linked, manualDestination: native)
        }

        _ = try await coordinator.copyThreeDSSave(for: game, choices: choices, from: .manual, to: .manual,
                                                   manualSource: linked, manualDestination: manualCard)
        try coldBoot(manualRoot, expected: 2)

        do {
            let lock = try SaveProfileAccess(builtInRoot)
            defer { withExtendedLifetime(lock) {} }
            await #expect(throws: StudioError.self) {
                _ = try await coordinator.copyThreeDSSave(for: game, choices: choices, from: .manual, to: .builtIn,
                                                           manualSource: manualCard, manualDestination: nil)
            }
            #expect(try Data(contentsOf: save.archiveDirectory(on: builtIn).appending(path: "profile/Counter.bin")) == counterOne)
        }
        let migrated = try await coordinator.copyThreeDSSave(for: game, choices: choices, from: .manual, to: .builtIn,
                                                             manualSource: manualCard, manualDestination: nil)
        try coldBoot(builtInRoot, expected: 2)

        let previous = try #require(migrated.backups.first { previous in
            let before = save.archiveDirectory(on: previous).appending(path: "profile/Counter.bin")
            return (try? Data(contentsOf: before)) == counterOne
        })
        let createdBackup = try #require(migrated.backup).resolvingSymlinksInPath().standardizedFileURL
        let gameBackups = builtInRoot.appending(path: "3DS Save Backups").resolvingSymlinksInPath().standardizedFileURL
        #expect(createdBackup.deletingLastPathComponent().path == gameBackups.path)
        #expect(createdBackup.path == previous.resolvingSymlinksInPath().standardizedFileURL.path)
        _ = try await coordinator.copyThreeDSSave(for: game, choices: choices, from: .backup(previous), to: .builtIn,
                                                   manualSource: nil, manualDestination: nil)
        try coldBoot(builtInRoot, expected: 1)
    }
}

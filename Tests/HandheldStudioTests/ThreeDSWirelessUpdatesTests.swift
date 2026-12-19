import Foundation
@testable import ModernPlatforms
import Testing

@Test func wirelessUpdatePreflightKeepsBothPlayersStorageIsolated() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory
        .appending(path: "HandheldWirelessCard-\(UUID().uuidString)", directoryHint: .isDirectory)
        .resolvingSymlinksInPath()
    defer { try? files.removeItem(at: root) }
    let first = root.appending(path: "Player 1", directoryHint: .isDirectory)
    let second = root.appending(path: "Player 2", directoryHint: .isDirectory)
    let settings = second.appending(path: "config/azahar-emu/qt-config.ini")
    try files.createDirectory(at: first, withIntermediateDirectories: true)
    try files.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)

    let path = second.appending(path: "My SD Card", directoryHint: .isDirectory)
    let config = """
        [Data%20Storage]
        use_custom_storage=true
        use_custom_storage\\default=false
        sdmc_directory="\(path.path)"
        nand_directory="\(first.path)"
        """
    try config.write(to: settings, atomically: true, encoding: .utf8)
    let original = root.appending(path: "Single Player")
    let store = ThreeDSUpdateStore(sdCard: original, baseTitleID: 0x000400000F57A300)
    let updates = ThreeDSWirelessUpdates(first: store, second: store)
    do {
        _ = try updates.prepare(firstProfile: first, secondProfile: second)
        Issue.record("Expected the second player's shared storage to be rejected")
    } catch let failure as ThreeDSWirelessUpdates.Failure {
        #expect(failure.player == .second)
        #expect(failure.step == .wirelessStorage)
        #expect(failure.cause as? AzaharSDCard.Issue == .sharedWirelessStorage)
    }
    #expect(try files.contentsOfDirectory(atPath: first.path).isEmpty)

    let corrected = config.replacingOccurrences(of: "nand_directory=\"\(first.path)\"",
                                                  with: "nand_directory=\"\(second.path)/Custom NAND\"")
    try corrected.write(to: settings, atomically: true, encoding: .utf8)
    #expect(try AzaharSDCard.wireless(profile: second).path == second.appending(path: "data/azahar-emu/sdmc").path)
    try files.createDirectory(at: path, withIntermediateDirectories: true)
    #expect(try AzaharSDCard.wireless(profile: second).path == path.path)
    #expect(try updates.prepare(firstProfile: first, secondProfile: second) == [.baseGame, .baseGame])
}

@Test func wirelessUpdatePreflightPreservesSynchronizationFailure() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "HandheldWirelessUpdateFailure-\(UUID())", directoryHint: .isDirectory)
        .resolvingSymlinksInPath()
    defer { try? files.removeItem(at: root) }
    let first = root.appending(path: "Player 1", directoryHint: .isDirectory)
    let second = root.appending(path: "Player 2", directoryHint: .isDirectory)
    for profile in [first, second] { try files.createDirectory(at: profile, withIntermediateDirectories: true) }
    let source = root.appending(path: "Single Player")
    let store = ThreeDSUpdateStore(sdCard: source, baseTitleID: 0x000400000F57A300)
    let updates = ThreeDSWirelessUpdates(first: nil, second: store)
    let original = Data([0x27, 0xba, 0x17])
    try original.write(to: source)

    do {
        _ = try updates.prepare(firstProfile: first, secondProfile: second)
        Issue.record("Expected a non-directory update source to be rejected")
    } catch let failure as ThreeDSWirelessUpdates.Failure {
        #expect(failure.player == .second)
        #expect(failure.step == .synchronization)
        #expect(failure.cause as? ThreeDSUpdateStore.Issue == .unsafeLayout)
    }
    #expect(try files.contentsOfDirectory(atPath: second.path).isEmpty)
    #expect(try Data(contentsOf: source) == original)

    try files.removeItem(at: source)
    let zero = String(repeating: "0", count: 32)
    let relative = "Nintendo 3DS/\(zero)/\(zero)/title/0004000e/0f57a300/content/00000000.app"
    let program = source.appending(path: relative)
    try files.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
    try original.write(to: program)
    #expect(try updates.prepare(firstProfile: first, secondProfile: second) == [nil, .installed(version: nil)])
    let target = try AzaharSDCard.wireless(profile: second).appending(path: relative)
    #expect(try Data(contentsOf: target) == original)
}

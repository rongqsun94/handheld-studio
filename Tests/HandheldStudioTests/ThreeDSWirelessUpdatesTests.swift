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
    #expect(throws: AzaharSDCard.Issue.sharedWirelessStorage) {
        try updates.prepare(firstProfile: first, secondProfile: second)
    }
    #expect(try files.contentsOfDirectory(atPath: first.path).isEmpty)

    let corrected = config.replacingOccurrences(of: "nand_directory=\"\(first.path)\"",
                                                  with: "nand_directory=\"\(second.path)/Custom NAND\"")
    try corrected.write(to: settings, atomically: true, encoding: .utf8)
    #expect(try AzaharSDCard.wireless(profile: second).path == second.appending(path: "data/azahar-emu/sdmc").path)
    try files.createDirectory(at: path, withIntermediateDirectories: true)
    #expect(try AzaharSDCard.wireless(profile: second).path == path.path)
    #expect(try updates.prepare(firstProfile: first, secondProfile: second) == ["本体", "本体"])
}

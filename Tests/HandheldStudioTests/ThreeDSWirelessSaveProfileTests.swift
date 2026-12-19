import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

@Test
func threeDSWirelessSaveProfilesFollowGameAndPlayerOrder() throws {
    let files = FileManager.default
    let base = files.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ThreeDSWirelessSaves-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: base) }
    let paths = StudioPaths(data: base)
    let primary = Game(id: UUID(), url: base.appending(path: "Primary.cci"), platform: .threeDS)
    let partner = Game(id: UUID(), url: base.appending(path: "Partner.cci"), platform: .threeDS)
    let unrelated = Game(id: UUID(), url: base.appending(path: "Unrelated.nds"), platform: .ds)
    let samePair = paths.wirelessLinkDirectory(primary, with: primary, console: .threeDS)
    let forwardPair = paths.wirelessLinkDirectory(primary, with: partner, console: .threeDS)
    let reversePair = paths.wirelessLinkDirectory(partner, with: primary, console: .threeDS)
    let irrelevant = paths.wirelessLinkDirectory(primary, with: unrelated, console: .threeDS)
    let knownGood = [(samePair, 1), (samePair, 2), (forwardPair, 1), (reversePair, 2)]
    for (root, player) in knownGood + [(forwardPair, 2), (reversePair, 1), (irrelevant, 1)] {
        let profile = root.appending(path: "Player \(player)", directoryHint: .isDirectory)
        try files.createDirectory(at: profile.appending(path: "data/azahar-emu"), withIntermediateDirectories: true)
        try files.createDirectory(at: profile.appending(path: "config/azahar-emu"), withIntermediateDirectories: true)
    }

    let games = [unrelated, partner, primary]
    let found = ThreeDSWirelessSaveProfile.candidates(for: primary, games: games, paths: paths)
    #expect(found == ThreeDSWirelessSaveProfile.candidates(for: primary, games: Array(games.reversed()), paths: paths))
    #expect(found.map(\.root) == knownGood.map(\.0))
    #expect(found.map(\.player) == [1, 2, 1, 2])
    #expect(found.map(\.label) == ["联机玩家 1 · Primary", "联机玩家 2 · Primary", "联机玩家 1 · Partner", "联机玩家 2 · Partner"])
    for profile in found {
        let card = try profile.sdCard()
        #expect(card.path == profile.root.appending(path: "Player \(profile.player)/data/azahar-emu/sdmc").path)
        #expect(!files.fileExists(atPath: card.path))
    }

    let changed = try #require(found.last)
    let player = changed.root.appending(path: "Player \(changed.player)", directoryHint: .isDirectory)
    try files.removeItem(at: player)
    try files.createSymbolicLink(at: player, withDestinationURL: forwardPair.appending(path: "Player 1"))
    #expect(throws: StudioError.self) { try changed.sdCard() }
    #expect(ThreeDSWirelessSaveProfile.candidates(for: primary, games: games, paths: paths) == Array(found.dropLast()))
}

@Test
func threeDSWirelessSaveCandidatesDisambiguateSameTitleBackups() throws {
    let files = FileManager.default
    let base = files.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ThreeDSWirelessNames-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: base) }
    let paths = StudioPaths(data: base)
    let primary = Game(id: UUID(), url: base.appending(path: "Primary.cci"), platform: .threeDS)
    let first = Game(id: UUID(), url: base.appending(path: "A/Identical.cci"), platform: .threeDS, catalogName: "Same")
    let second = Game(id: UUID(), url: base.appending(path: "B/Identical.cci"), platform: .threeDS, catalogName: "Same")
    let third = Game(id: UUID(), url: base.appending(path: "C/Different.cci"), platform: .threeDS, catalogName: "Same")
    for partner in [first, second, third] {
        let player = paths.wirelessLinkDirectory(primary, with: partner, console: .threeDS).appending(path: "Player 1")
        for directory in ["data/azahar-emu", "config/azahar-emu"] {
            try files.createDirectory(at: player.appending(path: directory), withIntermediateDirectories: true)
        }
    }
    let candidates = ThreeDSWirelessSaveProfile.candidates(for: primary, games: [third, first, second], paths: paths)
    #expect(Set(candidates.map(\.label)) == [
        "联机玩家 1 · Same（\(first.url.path)）",
        "联机玩家 1 · Same（\(second.url.path)）",
        "联机玩家 1 · Same（Different.cci）"
    ])
}

@Test
func threeDSWirelessSaveResolverOnlyUsesItsPlayersCanonicalStorage() throws {
    let files = FileManager.default
    let base = files.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ThreeDSWirelessDirectories-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: base) }
    let player = base.appending(path: "Player 1", directoryHint: .isDirectory)
    let config = player.appending(path: "config/azahar-emu/qt-config.ini")
    let sdCard = player.appending(path: "Custom SD", directoryHint: .isDirectory)
    try files.createDirectory(at: sdCard, withIntermediateDirectories: true)
    try files.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    let settings = """
        [Data Storage]
        use_custom_storage=true
        use_virtual_sd=false
        sdmc_directory="\(sdCard.path)"
        """
    try settings.write(to: config, atomically: true, encoding: .utf8)
    #expect(try AzaharSDCard.wireless(profile: player) == sdCard)

    let alias = player.appending(path: "Alias", directoryHint: .isDirectory)
    try files.createSymbolicLink(at: alias, withDestinationURL: sdCard)
    try settings.replacingOccurrences(of: sdCard.path, with: alias.path)
        .write(to: config, atomically: true, encoding: .utf8)
    #expect(throws: AzaharSDCard.Issue.sharedWirelessStorage) { try AzaharSDCard.wireless(profile: player) }

    let other = base.appending(path: "Shared Settings")
    try settings.write(to: other, atomically: true, encoding: .utf8)
    try files.removeItem(at: config)
    try files.createSymbolicLink(at: config, withDestinationURL: other)
    #expect(throws: AzaharSDCard.Issue.sharedWirelessStorage) { try AzaharSDCard.wireless(profile: player) }
}

@Test
func threeDSWirelessSaveLeasesRejectConflictsAndReleaseAfterTransfer() throws {
    let files = FileManager.default
    let base = files.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: "ThreeDSWirelessLease-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: base) }
    let first = base.appending(path: "Pair A", directoryHint: .isDirectory)
    let second = base.appending(path: "Pair B", directoryHint: .isDirectory)
    for root in [first, second] { try files.createDirectory(at: root, withIntermediateDirectories: true) }

    let result = try LocalWirelessSession.withIdleThreeDSProfiles([first, first]) {
        #expect(throws: LocalWirelessSession.LinkError.alreadyRunning) {
            try LocalWirelessSession.withIdleThreeDSProfiles([second, first]) { Issue.record("Acquired a busy 3DS profile") }
        }
        return try LocalWirelessSession.withIdleThreeDSProfiles([second]) { 5 }
    }
    #expect(result == 5)
    #expect(try LocalWirelessSession.withIdleThreeDSProfiles([first, second]) { 6 } == 6)
    #expect(throws: LocalWirelessSession.LinkError.invalidProfiles) {
        try LocalWirelessSession.withIdleSwitchProfiles([(root: first, console: .threeDS)]) {
            Issue.record("Acquired a 3DS profile using the Switch API")
        }
    }
    let alias = base.appending(path: "Pair Alias", directoryHint: .isDirectory)
    try files.createSymbolicLink(at: alias, withDestinationURL: first)
    #expect(throws: LocalWirelessSession.LinkError.invalidProfiles) {
        try LocalWirelessSession.withIdleThreeDSProfiles([alias]) { Issue.record("Acquired a symbolic link as a 3DS profile") }
    }
}

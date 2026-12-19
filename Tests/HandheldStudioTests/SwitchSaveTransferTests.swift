import Darwin
import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

@Test
func switchSaveSlotsPreferEdensNewLayoutAndMatchRyubingAccountExtraData() throws {
    let fixture = try SwitchSaveFixture(title: 0x0100000012AB207A)
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let newEden = try fixture.makeEdenSlot(newLayout: true)
    let legacyEden = try fixture.makeEdenSlot(newLayout: false)
    try Data([7]).write(to: legacyEden.appending(path: "progress.bin"))

    let ryubing = try fixture.makeRyubingSlot(index: "0000000000000001")
    let workingSave = ryubing.deletingLastPathComponent().appending(path: "1")
    try fixture.makeDirectory(workingSave)
    try Data([8]).write(to: workingSave.appending(path: "progress.bin"))
    let anotherTitle = try fixture.makeRyubingSlot(index: "0000000000000002", title: 0x0100000012AB3000)
    let deviceSave = try fixture.makeRyubingSlot(index: "0000000000000003", type: 3)
    let symlink = fixture.ryubing.saveRoot.appending(path: "0000000000000004")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: ryubing.deletingLastPathComponent())

    let slots = try fixture.transfer.slots()
    #expect(slots.count == 2)
    let edenSlot = try #require(slots.first { $0.engine == .eden })
    #expect(try canonicalPath(edenSlot.folder) == canonicalPath(newEden))
    #expect(edenSlot.userID == "00112233445566778899aabbccddeeff")
    #expect(edenSlot.userName == "Eden Test User")
    #expect(!edenSlot.hasSave)
    let ryuSlot = try #require(slots.first { $0.engine == .ryubing })
    #expect(try canonicalPath(ryuSlot.folder) == canonicalPath(ryubing))
    #expect(ryuSlot.userID == "112233445566778899aabbccddeeff00")
    #expect(ryuSlot.userName == "Ryubing Test User")
    #expect(!ryuSlot.hasSave)
    let observed = try slots.map { try canonicalPath($0.folder) }
    #expect(try !observed.contains(canonicalPath(anotherTitle)))
    #expect(try !observed.contains(canonicalPath(deviceSave)))

    try FileManager.default.removeItem(at: newEden)
    let legacySlot = try #require(try fixture.transfer.slots().first { $0.engine == .eden })
    #expect(try canonicalPath(legacySlot.folder) == canonicalPath(legacyEden))
    #expect(legacySlot.userID == edenSlot.userID)
    #expect(legacySlot.userName == edenSlot.userName)
    #expect(legacySlot.hasSave)
}

@Test
func switchSaveTransferBacksUpBothEnginesAndRestoresOnlyGuestFiles() throws {
    let fixture = try SwitchSaveFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let eden = try fixture.makeEdenSlot(newLayout: false)
    let ryubing = try fixture.makeRyubingSlot(index: "0000000000000001")
    let edenProgress = eden.appending(path: "progress.bin")
    let ryubingProgress = ryubing.appending(path: "progress.bin")
    let edenMetadata = eden.appending(path: ".yuzu_save_size")
    let ryubingMetadata = ryubing.deletingLastPathComponent().appending(path: "ExtraData0")
    let ryuExtra = try Data(contentsOf: ryubingMetadata)
    let originalEdenSize = Data(repeating: 0x40, count: 0x10)
    try originalEdenSize.write(to: edenMetadata)
    try Data([3]).write(to: edenProgress)
    try Data([6]).write(to: ryubingProgress)
    try Data([4]).write(to: ryubing.appending(path: "old-only.bin"))
    try Data([5]).write(to: eden.appending(path: ".DS_Store"))
    let profileNotes = eden.appending(path: "Profiles")
    try fixture.makeDirectory(profileNotes)
    try Data([1, 2]).write(to: profileNotes.appending(path: "selection.bin"))

    let slots = try fixture.transfer.slots()
    let edenSlot = try #require(slots.first { $0.engine == .eden })
    let ryuSlot = try #require(slots.first { $0.engine == .ryubing })
    let oldRyubing = try #require(try fixture.transfer.copy(from: .slot(edenSlot), to: ryuSlot))
    #expect(oldRyubing.record.engine == .ryubing)
    #expect(oldRyubing.record.titleID == fixture.titleID)
    #expect(try Data(contentsOf: oldRyubing.contents.appending(path: "progress.bin")) == Data([6]))
    #expect(try Data(contentsOf: oldRyubing.contents.appending(path: "old-only.bin")) == Data([4]))
    #expect(try Data(contentsOf: ryubingProgress) == Data([3]))
    #expect(try Data(contentsOf: ryubing.appending(path: "Profiles/selection.bin")) == Data([1, 2]))
    #expect(try Data(contentsOf: edenProgress) == Data([3]))
    for name in [".yuzu_save_size", ".DS_Store", "old-only.bin"] {
        #expect(!FileManager.default.fileExists(atPath: ryubing.appending(path: name).path))
    }

    try Data([9]).write(to: ryubingProgress)
    let oldEden = try #require(try fixture.transfer.copy(from: .slot(ryuSlot), to: edenSlot))
    #expect(oldEden.record.engine == .eden)
    #expect(try Data(contentsOf: edenProgress) == Data([9]))
    #expect(try Data(contentsOf: edenMetadata) == originalEdenSize)
    #expect(try Data(contentsOf: oldEden.contents.appending(path: "progress.bin")) == Data([3]))
    #expect(!FileManager.default.fileExists(atPath: oldEden.contents.appending(path: ".yuzu_save_size").path))

    _ = try fixture.transfer.copy(from: .backup(oldRyubing), to: ryuSlot)
    #expect(try Data(contentsOf: ryubingProgress) == Data([6]))
    #expect(try Data(contentsOf: ryubing.appending(path: "old-only.bin")) == Data([4]))
    #expect(try Data(contentsOf: ryubingMetadata) == ryuExtra)
    _ = try fixture.transfer.copy(from: .backup(oldEden), to: edenSlot)
    #expect(try Data(contentsOf: edenProgress) == Data([3]))
    #expect(try Data(contentsOf: edenMetadata) == originalEdenSize)
    #expect(try fixture.transfer.backups().count == 4)
}

@Test
func switchSaveTransferLeavesProgressUntouchedWhenRyubingHasMountedIt() throws {
    let fixture = try SwitchSaveFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let eden = try fixture.makeEdenSlot(newLayout: false)
    let ryubing = try fixture.makeRyubingSlot(index: "0000000000000001")
    try Data([3]).write(to: eden.appending(path: "progress.bin"))
    let target = ryubing.appending(path: "progress.bin")
    try Data([6]).write(to: target)
    let lock = ryubing.deletingLastPathComponent().appending(path: ".lock")
    let descriptor = open(lock.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

    let slots = try fixture.transfer.slots()
    let edenSlot = try #require(slots.first { $0.engine == .eden })
    let ryuSlot = try #require(slots.first { $0.engine == .ryubing })
    #expect(throws: SwitchSaveTransfer.Issue.inUse) { try fixture.transfer.copy(from: .slot(edenSlot), to: ryuSlot) }
    #expect(try Data(contentsOf: target) == Data([6]))
    #expect(try fixture.transfer.backups().isEmpty)
}

@Test
func switchSaveTransferRejectsAnEmptyOrUnsafeSourceWithoutChangingProgress() throws {
    let fixture = try SwitchSaveFixture()
    let files = FileManager.default
    defer { try? files.removeItem(at: fixture.root) }
    let eden = try fixture.makeEdenSlot(newLayout: true)
    let ryubing = try fixture.makeRyubingSlot(index: "0000000000000001")
    let target = ryubing.appending(path: "progress.bin")
    try Data([6]).write(to: target)

    let slots = try fixture.transfer.slots()
    let edenSlot = try #require(slots.first { $0.engine == .eden })
    let ryuSlot = try #require(slots.first { $0.engine == .ryubing })
    #expect(throws: SwitchSaveTransfer.Issue.sameSourceAndDestination) {
        try fixture.transfer.copy(from: .slot(ryuSlot), to: ryuSlot)
    }
    #expect(throws: SwitchSaveTransfer.Issue.sourceEmpty) {
        try fixture.transfer.copy(from: .slot(edenSlot), to: ryuSlot)
    }
    try files.createSymbolicLink(at: eden.appending(path: "linked-save.bin"), withDestinationURL: target)
    #expect(throws: SwitchSaveTransfer.Issue.unsupportedFile) {
        try fixture.transfer.copy(from: .slot(edenSlot), to: ryuSlot)
    }
    #expect(try Data(contentsOf: target) == Data([6]))
    #expect(try fixture.transfer.backups().isEmpty)
}

@Test
func switchSaveTransferAlertsKeepValidationAndSystemDiagnostics() {
    let validation: any Error = SwitchSaveTransfer.Issue.destinationLocationChanged
    let inUse: any Error = SwitchSaveTransfer.Issue.inUse
    let systemError = POSIXError(.EIO)
    #expect(RuntimeAlerts.message(for: validation) == "目标存档位置已变化。请刷新存档列表。")
    #expect(RuntimeAlerts.message(for: inUse) == "这个存档正在使用。请退出模拟器或等另一项复制完成。")
    #expect(RuntimeAlerts.message(for: systemError) == systemError.localizedDescription)
}

@Test
func switchWirelessSavesCanSeedAndResumeWithoutReplacingTheOtherPlayer() throws {
    let fixture = try SwitchSaveFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let saves = StudioPaths(data: fixture.root)
    let game = Game(id: UUID(), url: fixture.root.appending(path: "Version One.xci"), platform: .switchConsole)
    let partner = Game(id: UUID(), url: fixture.root.appending(path: "Version Two.xci"), platform: .switchConsole)
    let candidates = SwitchWirelessSaveProfile.candidates(for: game, games: [game, partner], paths: saves)
    let ownProfiles = candidates.filter { $0.console == .switchRyubing && $0.position.firstGame == game.id &&
        $0.position.secondGame == game.id }
    #expect(ownProfiles.count == 2)
    let first = try #require(ownProfiles.first { $0.position.player == 1 })
    let second = try #require(ownProfiles.first { $0.position.player == 2 })
    let edenOpponent = try #require(candidates.first { $0.console == .switchConsole && $0.position.firstGame == partner.id })
    #expect(edenOpponent.position.player == 2)
    #expect(edenOpponent.label.contains("Version Two"))
    let solo = try fixture.makeRyubingSlot(index: "0000000000000001")
    let firstProfile = try createWirelessSaveProfile(first, fixture: fixture)
    let secondProfile = try createWirelessSaveProfile(second, fixture: fixture)
    let opponentProfile = try createWirelessSaveProfile(edenOpponent, fixture: fixture)
    let playerOne = try fixture.makeRyubingSlot(index: "0000000000000001", in: firstProfile)
    let playerTwo = try fixture.makeRyubingSlot(index: "0000000000000001", in: secondProfile)
    let edenPlayer = try fixture.makeEdenSlot(newLayout: true, in: opponentProfile)
    let foreign = try fixture.makeRyubingSlot(index: "0000000000000002", title: fixture.title + 0x2000, in: secondProfile)
    let progressName = "progress.bin"
    for (folder, value) in [(solo, UInt8(3)), (playerOne, 5), (playerTwo, 9), (edenPlayer, 12), (foreign, 55)] {
        try Data([value]).write(to: folder.appending(path: progressName))
    }
    let extra = playerOne.deletingLastPathComponent().appending(path: "ExtraData0")
    let originalExtra = try Data(contentsOf: extra)
    let model = try #require(SwitchSaveTransfer(titleID: fixture.titleID, eden: nil, ryubing: fixture.ryubing,
                                                wirelessProfiles: candidates, backupRoot: fixture.transfer.backupRoot,
                                                lockRoot: fixture.transfer.lockRoot))
    let slots = try model.slots()
    #expect(slots.count == 4)
    let soloSlot = try #require(slots.first { $0.wireless == nil })
    let firstSlot = try #require(slots.first { $0.wireless == first })
    let secondSlot = try #require(slots.first { $0.wireless == second })
    let edenSlot = try #require(slots.first { $0.wireless == edenOpponent })
    #expect(firstSlot.userID == secondSlot.userID && soloSlot.userID == firstSlot.userID)
    #expect(firstSlot.label != secondSlot.label)

    let localBackup = try #require(try model.copy(from: .slot(soloSlot), to: firstSlot))
    #expect(try Data(contentsOf: playerOne.appending(path: progressName)) == Data([3]))
    #expect(try Data(contentsOf: playerTwo.appending(path: progressName)) == Data([9]))
    #expect(try Data(contentsOf: extra) == originalExtra)
    #expect(try Data(contentsOf: localBackup.contents.appending(path: progressName)) == Data([5]))
    #expect(localBackup.matchesOrigin(firstSlot))
    #expect(!localBackup.matchesOrigin(secondSlot) && !localBackup.matchesOrigin(soloSlot))

    try Data([8]).write(to: playerOne.appending(path: progressName))
    let soloBackup = try #require(try model.copy(from: .slot(firstSlot), to: soloSlot))
    #expect(try Data(contentsOf: solo.appending(path: progressName)) == Data([8]))
    #expect(try Data(contentsOf: soloBackup.contents.appending(path: progressName)) == Data([3]))
    #expect(soloBackup.matchesOrigin(soloSlot) && !soloBackup.matchesOrigin(firstSlot))
    _ = try model.copy(from: .backup(localBackup), to: firstSlot)
    #expect(try Data(contentsOf: playerOne.appending(path: progressName)) == Data([5]))

    _ = try model.copy(from: .slot(edenSlot), to: soloSlot)
    #expect(try Data(contentsOf: solo.appending(path: progressName)) == Data([12]))
    #expect(try Data(contentsOf: edenPlayer.appending(path: progressName)) == Data([12]))
    #expect(try Data(contentsOf: foreign.appending(path: progressName)) == Data([55]))
}

@Test
func switchWirelessSaveCopyRejectsAnInUsePairAndAProfileAliasedOutsideItsPlayer() throws {
    let fixture = try SwitchSaveFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let game = Game(id: UUID(), url: fixture.root.appending(path: "Game.xci"), platform: .switchConsole)
    let candidates = SwitchWirelessSaveProfile.candidates(for: game, games: [game], paths: StudioPaths(data: fixture.root))
    let active = try #require(candidates.first { $0.console == .switchConsole && $0.position.player == 1 })
    let aliased = try #require(candidates.first { $0.console == .switchConsole && $0.position.player == 2 })
    let localProfile = try createWirelessSaveProfile(active, fixture: fixture)
    let local = try fixture.makeEdenSlot(newLayout: true, in: localProfile)
    let solo = try fixture.makeEdenSlot(newLayout: true)
    try Data([7]).write(to: local.appending(path: "progress.bin"))
    try Data([8]).write(to: solo.appending(path: "progress.bin"))
    let outside = try createWirelessSaveProfile(aliased, fixture: fixture)
    let settings = try #require(outside.edenConfiguration)
    let path = fixture.eden.saveRoot.deletingLastPathComponent().deletingLastPathComponent()
    try Data("[Data%20Storage]\nsave_directory=\(path.path)\n".utf8).write(to: settings.appending(path: "qt-config.ini"))
    #expect(aliased.profile == nil)

    let lock = active.root.appending(path: ".eden-profile.lock")
    let descriptor = open(lock.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

    let model = try #require(SwitchSaveTransfer(titleID: fixture.titleID, eden: fixture.eden, ryubing: nil,
                                                wirelessProfiles: candidates, backupRoot: fixture.transfer.backupRoot,
                                                lockRoot: fixture.transfer.lockRoot))
    let slots = try model.slots()
    #expect(slots.count == 2)
    let first = try #require(slots.first { $0.wireless == active })
    let other = try #require(slots.first { $0.wireless == nil })
    #expect(throws: (any Error).self) { try model.copy(from: .slot(first), to: other) }
    #expect(throws: (any Error).self) { try model.copy(from: .slot(other), to: first) }
    #expect(try Data(contentsOf: local.appending(path: "progress.bin")) == Data([7]))
    #expect(try Data(contentsOf: solo.appending(path: "progress.bin")) == Data([8]))
    #expect(try model.backups().isEmpty)
    try #require(flock(descriptor, LOCK_UN) == 0)
    _ = try model.copy(from: .slot(first), to: other)
    #expect(try Data(contentsOf: solo.appending(path: "progress.bin")) == Data([7]))
}

private func createWirelessSaveProfile(_ location: SwitchWirelessSaveProfile,
                                       fixture: SwitchSaveFixture) throws -> SwitchSystemProfile {
    let player = location.root.appending(path: "Player \(location.position.player)", directoryHint: .isDirectory)
    try fixture.makeDirectory(player)
    if location.console == .switchConsole {
        try fixture.makeDirectory(player.appending(path: "data/eden"))
        try fixture.makeDirectory(player.appending(path: "config/eden"))
    }
    return try #require(location.profile)
}

private func canonicalPath(_ url: URL) throws -> String {
    let resolved = try #require(url.path.withCString { realpath($0, nil) })
    defer { free(resolved) }
    return String(cString: resolved)
}

private struct SwitchSaveFixture {
    let root: URL
    let title: UInt64
    let eden: SwitchSystemProfile
    let ryubing: SwitchSystemProfile
    let transfer: SwitchSaveTransfer

    var titleID: String { String(format: "%016llX", title) }

    init(title: UInt64 = 0x0100000012AB2000) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SwitchSave-\(UUID())", directoryHint: .isDirectory)
        self.title = title
        eden = try #require(SwitchSystemProfile(engine: .eden, application: root.appending(path: "Eden.app"),
                                                environment: ["XDG_DATA_HOME": root.appending(path: "Data").path], home: root))
        ryubing = try #require(SwitchSystemProfile(engine: .ryubing, application: root.appending(path: "Ryujinx.app"),
                                                   environment: ["HANDHELD_STUDIO_RYUBING_PROFILE": root.appending(path: "Ryubing").path],
                                                   home: root))
        transfer = try #require(SwitchSaveTransfer(titleID: String(format: "%016llX", title), eden: eden, ryubing: ryubing,
                                                   backupRoot: root.appending(path: "Backups"), lockRoot: root.appending(path: "Locks")))
        try makeDirectory(eden.accountProfiles.deletingLastPathComponent())
        try makeDirectory(ryubing.accountProfiles.deletingLastPathComponent())

        var edenProfile = Data(repeating: 0, count: 0x650)
        let account: [UInt8] = [0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        edenProfile.replaceSubrange(0x10..<0x20, with: account)
        edenProfile.replaceSubrange(0x20..<0x30, with: account)
        edenProfile.replaceSubrange(0x38..<0x46, with: "Eden Test User".utf8)
        try edenProfile.write(to: eden.accountProfiles)
        let ryuProfile = #"{"profiles":[{"user_id":"112233445566778899aabbccddeeff00","name":"Ryubing Test User"}]}"#
        try Data(ryuProfile.utf8).write(to: ryubing.accountProfiles)
    }

    func makeEdenSlot(newLayout: Bool, in profile: SwitchSystemProfile? = nil) throws -> URL {
        let relative = newLayout
            ? "account/00112233445566778899aabbccddeeff/\(String(titleID.dropLast(2)))00/0"
            : "0000000000000000/FFEEDDCCBBAA99887766554433221100/\(titleID)"
        let folder = (profile ?? eden).saveRoot.appending(path: relative, directoryHint: .isDirectory)
        try makeDirectory(folder)
        return folder
    }

    func makeRyubingSlot(index: String, title: UInt64? = nil, type: UInt8 = 1,
                         in profile: SwitchSystemProfile? = nil) throws -> URL {
        let slot = (profile ?? ryubing).saveRoot.appending(path: index, directoryHint: .isDirectory)
        let folder = slot.appending(path: "0", directoryHint: .isDirectory)
        try makeDirectory(folder)
        var metadata = Data(repeating: 0, count: 0x200)
        for (offset, value) in [(0, title ?? self.title), (8, 0x1122334455667788), (16, 0x99AABBCCDDEEFF00)] {
            metadata.replaceSubrange(offset..<(offset + 8), with: (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
        }
        metadata[0x20] = type
        try metadata.write(to: slot.appending(path: "ExtraData0"))
        return folder
    }

    func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

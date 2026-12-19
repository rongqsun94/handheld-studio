import Darwin
import Foundation
import ModernPlatforms
import Testing

@Test
func threeDSUpdateStoreRestoresExistingContentAndKeepsBaseSave() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "ThreeDSUpdateStore-\(UUID())", directoryHint: .isDirectory)
    let card = root.appending(path: "sdmc", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let store = ThreeDSUpdateStore(sdCard: card, baseTitleID: 0x000400000F57A200)
    #expect(try store.activeVersion() == nil)
    #expect(!files.fileExists(atPath: card.path))

    let zero = String(repeating: "0", count: 32)
    let titles = card.appending(path: "Nintendo 3DS/\(zero)/\(zero)/title", directoryHint: .isDirectory)
    let update = titles.appending(path: "0004000e/0f57a200/content", directoryHint: .isDirectory)
    let save = titles.appending(path: "00040000/0f57a200/data/00000001", directoryHint: .isDirectory)
    for folder in [update, save] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    let application = update.appending(path: "00000000.app")
    let battery = save.appending(path: "main")
    let originalContent = Data([0x27, 0xba, 0x17])
    let originalSave = Data([0x63, 0x01])
    try originalContent.write(to: application)
    try originalSave.write(to: battery)

    let active = try #require(try store.activeVersion())
    #expect(active.fingerprint?.hasPrefix("legacy-") == true)
    let disabled = try store.disable()
    #expect(disabled.active == nil)
    #expect(!files.fileExists(atPath: update.path))
    let backup = try #require(disabled.available.first)
    #expect(backup.source == .backup)
    #expect(backup.fingerprint == active.fingerprint)
    let restored = try store.activate(backup)
    #expect(try Data(contentsOf: application) == originalContent)
    #expect(try Data(contentsOf: battery) == originalSave)
    #expect(restored.active?.fingerprint == active.fingerprint)
    #expect(try store.disable().available.count == 1)
}

@Test
func threeDSUpdateStoreRefusesSymlinkedUpdateFolder() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "ThreeDSUpdateSymlink-\(UUID())", directoryHint: .isDirectory)
    let card = root.appending(path: "sdmc", directoryHint: .isDirectory)
    let target = root.appending(path: "other-title", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let zero = String(repeating: "0", count: 32)
    let title = card.appending(path: "Nintendo 3DS/\(zero)/\(zero)/title/0004000e/0f57a200", directoryHint: .isDirectory)
    for folder in [title, target] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
    try files.createSymbolicLink(at: title.appending(path: "content"), withDestinationURL: target)
    let existing = target.appending(path: "00000000.app")
    let original = Data([0x8a])
    try original.write(to: existing)
    let store = ThreeDSUpdateStore(sdCard: card, baseTitleID: 0x000400000F57A200)
    let destinationCard = root.appending(path: "player", directoryHint: .isDirectory)
    let destination = ThreeDSUpdateStore(sdCard: destinationCard, baseTitleID: store.baseTitleID)
    #expect(throws: ThreeDSUpdateStore.Issue.unsafeLayout) { try store.activeVersion() }
    #expect(throws: ThreeDSUpdateStore.Issue.unsafeLayout) { try store.disable() }
    #expect(throws: ThreeDSUpdateStore.Issue.unsafeLayout) { try store.synchronizeActiveUpdate(to: destination) }
    #expect(!files.fileExists(atPath: destinationCard.path))
    #expect(try Data(contentsOf: existing) == original)
}

@Test
func threeDSUpdateStoreReportsBusyWithoutChangingInstalledContent() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "ThreeDSUpdateLocked-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let card = root.appending(path: "sdmc", directoryHint: .isDirectory)
    let player = root.appending(path: "player", directoryHint: .isDirectory)
    let source = ThreeDSUpdateStore(sdCard: card, baseTitleID: 0x000400000F57A200)
    let destination = ThreeDSUpdateStore(sdCard: player, baseTitleID: source.baseTitleID)
    let zero = String(repeating: "0", count: 32)
    let titleRoot = "Nintendo 3DS/\(zero)/\(zero)/title"
    let updatePath = "\(titleRoot)/0004000e/0f57a200/content/00000000.app"
    let application = card.appending(path: updatePath)
    let battery = card.appending(path: "\(titleRoot)/00040000/0f57a200/data/00000001/main")
    for file in [application, battery] {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    let contents = Data([0x27, 0xba, 0x17])
    let save = Data([0x63, 0x01])
    try contents.write(to: application)
    try save.write(to: battery)

    let lock = card.appending(path: ".handheld-studio-3ds-updates/0f57a200/.lock")
    try files.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

    #expect(throws: ThreeDSUpdateStore.Issue.busy) { try source.disable() }
    #expect(throws: ThreeDSUpdateStore.Issue.busy) { try source.synchronizeActiveUpdate(to: destination) }
    #expect(!files.fileExists(atPath: player.path))
    #expect(try Data(contentsOf: application) == contents)
    #expect(try Data(contentsOf: battery) == save)

    try #require(flock(descriptor, LOCK_UN) == 0)
    #expect(try source.synchronizeActiveUpdate(to: destination) == source.activeVersion())
    #expect(try Data(contentsOf: player.appending(path: updatePath)) == contents)
    #expect(try Data(contentsOf: battery) == save)
}

@Test
func threeDSUpdateStoreSynchronizesWirelessProfilesAndKeepsNativeBackups() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "ThreeDSWirelessUpdates-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let sourceCard = root.appending(path: "single-player", directoryHint: .isDirectory)
    let playerOneCard = root.appending(path: "player-one", directoryHint: .isDirectory)
    let playerTwoCard = root.appending(path: "player-two", directoryHint: .isDirectory)
    let source = ThreeDSUpdateStore(sdCard: sourceCard, baseTitleID: 0x000400000F57A200)
    let playerOne = ThreeDSUpdateStore(sdCard: playerOneCard, baseTitleID: source.baseTitleID)
    let playerTwo = ThreeDSUpdateStore(sdCard: playerTwoCard, baseTitleID: source.baseTitleID)
    #expect(try source.synchronizeActiveUpdate(to: playerOne) == nil)
    #expect(!files.fileExists(atPath: playerOneCard.path))

    let zero = String(repeating: "0", count: 32)
    let titles = "Nintendo 3DS/\(zero)/\(zero)/title"
    let update = "\(titles)/0004000e/0f57a200/content/00000000.app"
    let save = "\(titles)/00040000/0f57a200/data/00000001/main"
    let nativeUpdate = Data([0xcf, 0xc6])
    let firstUpdate = Data([0xab, 0xcd])
    let secondUpdate = Data([0x12, 0x34])
    let battery = Data([0x63, 0x01])
    let sourceFile = sourceCard.appending(path: update)
    let playerOneFile = playerOneCard.appending(path: update)
    let playerTwoFile = playerTwoCard.appending(path: update)
    let playerOneSave = playerOneCard.appending(path: save)
    for file in [sourceFile, playerOneFile, playerOneSave] {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try firstUpdate.write(to: sourceFile)
    try nativeUpdate.write(to: playerOneFile)
    try battery.write(to: playerOneSave)
    let originalNativeVersion = try #require(try playerOne.activeVersion())
    let originalSourceVersion = try #require(try source.activeVersion())

    #expect(try source.synchronizeActiveUpdate(to: playerOne) == originalSourceVersion)
    #expect(try source.synchronizeActiveUpdate(to: playerTwo) == originalSourceVersion)
    #expect(try Data(contentsOf: playerOneFile) == firstUpdate)
    #expect(try Data(contentsOf: playerTwoFile) == firstUpdate)
    #expect(try playerOne.status().available.count == 1)
    #expect(!files.fileExists(atPath: sourceCard.appending(path: ".handheld-studio-3ds-updates").path))

    try secondUpdate.write(to: sourceFile)
    #expect(try source.synchronizeActiveUpdate(to: playerOne) == source.activeVersion())
    #expect(try Data(contentsOf: playerOneFile) == secondUpdate)
    #expect(try Data(contentsOf: playerTwoFile) == firstUpdate)
    #expect(try Data(contentsOf: sourceFile) == secondUpdate)

    try files.removeItem(at: sourceFile)
    #expect(try source.synchronizeActiveUpdate(to: playerOne) == nil)
    #expect(try source.synchronizeActiveUpdate(to: playerTwo) == nil)
    #expect(!files.fileExists(atPath: playerOneFile.path))
    #expect(!files.fileExists(atPath: playerTwoFile.path))
    let available = try playerOne.status().available
    let native = try #require(available.first { $0.fingerprint == originalNativeVersion.fingerprint })
    #expect(available.count == 3)
    try playerOne.activate(native)
    #expect(try Data(contentsOf: playerOneFile) == nativeUpdate)
    #expect(try Data(contentsOf: playerOneSave) == battery)
}

import Foundation
import ModernPlatforms
import ROMCatalog
import Testing
@testable import HandheldStudio

@Test
func azaharCheatImportReadsNamesAndCodeWithoutEnablingImportedEntries() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "Azahar Cheat List \(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: file) }
    let exported = "\u{FEFF}[First]\r\n*citra_enabled\r\n*Notes\r\n10123456\t000000ab\r\n\r\n[第二条]\r\nD3000000 00100000\r\n20123456 00000012\r\n"
    try Data(exported.utf8).write(to: file)

    let entries = try GameCheat.readAzaharList(file)
    #expect(entries.map(\.name) == ["First", "第二条"])
    #expect(entries.map(\.code) == ["10123456 000000AB", "D3000000 00100000\n20123456 00000012"])
    #expect(entries.allSatisfy { !$0.enabled })
}

@Test
func azaharCheatImportReadsPlainCodesAndRejectsMalformedFiles() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "Gateway \(UUID()).txt")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("00123456 000000AA\n".utf8).write(to: file)
    let entry = try #require(GameCheat.readAzaharList(file).first)
    #expect(entry.name == file.deletingPathExtension().lastPathComponent)
    #expect(!entry.enabled)

    for invalid in ["[Name]\n00123456 extra", "[  ]\n00123456 00000000", "*comment\n", "00123456\0 00000000"] {
        try Data(invalid.utf8).write(to: file)
        #expect(throws: StudioError.self) { try GameCheat.readAzaharList(file) }
    }
}

private let updateFixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/azahar-update-fixture", directoryHint: .isDirectory)
private let updateGame = updateFixtures.appending(path: "Handheld 3DS Update Probe.cci")
private let updatePackage = updateFixtures.appending(path: "Handheld 3DS Update Probe 1.0.1.cia")

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: updateGame.path) &&
                   FileManager.default.fileExists(atPath: updatePackage.path)))
    @MainActor
    func azaharCheatsStayWithTheirInstalledGameVersion() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-3ds-cheat-version-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([updateGame]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        let title = try #require(ThreeDSUpdateArchive.baseTitleID(for: game.url))
        let store = ThreeDSUpdateStore(sdCard: paths.azaharBuiltInSDCard(for: game), baseTitleID: title)
        let package = try ThreeDSUpdateArchive.inspect(updatePackage, baseTitleID: title)
        let baseCheat = GameCheat(name: "Base diagnostic", code: "0011A008 00000010", enabled: false)
        let updateCheat = GameCheat(name: "Updated diagnostic", code: "0011A008 00000020", enabled: false)

        try await runtime.openInBackground(game)
        #expect(runtime.supportsCheats)
        try await runtime.saveCheats([baseCheat], sessionID: #require(runtime.snapshotSessionIdentity))
        try await runtime.closeInBackground()

        let installed = try store.install(package)
        try await runtime.openInBackground(game)
        #expect(runtime.supportsCheats)
        #expect(runtime.cheats.isEmpty)
        try await runtime.saveCheats([updateCheat], sessionID: #require(runtime.snapshotSessionIdentity))
        try await runtime.closeInBackground()

        try store.disable()
        try await runtime.openInBackground(game)
        #expect(runtime.cheats == [baseCheat])
        try await runtime.closeInBackground()

        try store.activate(#require(installed.available.first))
        try await runtime.openInBackground(game)
        #expect(runtime.cheats == [updateCheat])
    }
}

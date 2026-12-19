import Foundation
import StudioCoreSupport
import Testing
@testable import HandheldStudio

struct MacCartridgeSaveIOTests {
    @Test
    func exportProtectsOtherCartridgeDestinationsAndClockAliases() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-save-export-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let first = folder.appending(path: "Player 1.sav")
        let second = folder.appending(path: "Player 2.sav")
        let clock = folder.appending(path: "Clock.rtc")
        let clockAlias = folder.appending(path: "Clock alias.sav")
        let secondAlias = folder.appending(path: "Player 2 alias.sav")
        let ordinaryExport = folder.appending(path: "Export.sav")
        let firstBytes = Data([0x16, 0x17])
        let secondBytes = Data([0x83, 0x84])
        let clockBytes = Data([0x30, 0x31])
        try firstBytes.write(to: first)
        try secondBytes.write(to: second)
        try clockBytes.write(to: clock)
        try files.createSymbolicLink(at: clockAlias, withDestinationURL: clock)
        try files.linkItem(at: second, to: secondAlias)

        let targets: [BatterySaveStore.MemoryTarget] = [(0, first), (1, clock), (3, second)]
        let exported = Data([0xa5, 0xa6])
        let raw = MacCartridgeSaveExport(data: exported, hasMBC3Footer: false)
        let clocked = MacCartridgeSaveExport(data: exported + clockBytes, hasMBC3Footer: true)
        #expect(throws: MacCartridgeSaveError.exportOverwritesOtherActiveSave(name: "Clock.rtc")) {
            try raw.write(to: clockAlias, activeTargets: targets, playerMemoryID: 0)
        }
        #expect(throws: MacCartridgeSaveError.exportOverwritesOtherActiveSave(name: "Player 2.sav")) {
            try raw.write(to: secondAlias, activeTargets: targets, playerMemoryID: 0)
        }
        #expect(throws: MacCartridgeSaveError.clockedExportOverwritesActiveSave) {
            try clocked.write(to: first, activeTargets: targets, playerMemoryID: 0)
        }
        #expect(try Data(contentsOf: first) == firstBytes)
        #expect(try Data(contentsOf: second) == secondBytes)
        #expect(try Data(contentsOf: secondAlias) == secondBytes)
        #expect(try Data(contentsOf: clock) == clockBytes)
        #expect(try Data(contentsOf: clockAlias) == clockBytes)

        try raw.write(to: first, activeTargets: targets, playerMemoryID: 0)
        try raw.write(to: second, activeTargets: targets, playerMemoryID: 3)
        try raw.write(to: ordinaryExport, activeTargets: targets, playerMemoryID: 0)
        #expect(try Data(contentsOf: first) == exported)
        #expect(try Data(contentsOf: second) == exported)
        #expect(try Data(contentsOf: ordinaryExport) == exported)
        try clocked.write(to: ordinaryExport, activeTargets: targets, playerMemoryID: 0)
        #expect(try Data(contentsOf: ordinaryExport) == exported + clockBytes)
    }

    @Test
    func distinguishesInvalidCartridgeFilesFromMissingFilesAndSizeMismatches() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-save-errors-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let missing = folder.appending(path: "Missing.sav")
        let short = folder.appending(path: "Short.sav")
        let bytes = Data([0x12, 0x34])
        try bytes.write(to: short)

        #expect(throws: MacCartridgeSaveError.invalidSourceFile) {
            try MacCartridgeSaveImport.read(from: folder, platform: .gba, memorySize: 512, supportsMBC3: false)
        }
        #expect(throws: MacCartridgeSaveError.sizeMismatch) {
            try MacCartridgeSaveImport.read(from: short, platform: .gba, memorySize: 512, supportsMBC3: false)
        }
        do {
            _ = try MacCartridgeSaveImport.read(from: missing, platform: .gba, memorySize: 512, supportsMBC3: false)
            Issue.record("The missing save unexpectedly opened.")
        } catch {
            #expect((error as? POSIXError)?.code == .ENOENT)
            #expect(RuntimeAlerts.message(for: error) == error.localizedDescription)
        }
        #expect(try Data(contentsOf: short) == bytes)
    }

    @Test
    func localizesRollbackFailuresAndKeepsUnderlyingDetails() {
        let clockName = "Clock 100% %@.rtc"
        let rollback = MacCartridgeSaveError.unreadableSavedFile(name: clockName)
        let original = POSIXError(.EIO)
        let failure: any Error = GameBoyBatteryImport.RecoveryRequired(cause: original, rollbackError: rollback)

        #expect(!(failure is LocalizedError))
        #expect(RuntimeAlerts.message(for: failure).components(separatedBy: "\n") == [
            "无法恢复导入前的卡带存档和时钟。请保留导入前的备份文件。",
            original.localizedDescription,
            "无法读取存档「\(clockName)」。",
        ])
        #expect(RuntimeAlerts.gameBoySaveImported(includesClock: true) == "已导入存档和卡带时钟，旧存档与时钟已备份。")
        #expect(RuntimeAlerts.gameBoySaveImported(includesClock: false) == "已导入存档，旧存档与时钟已备份。")
        #expect(RuntimeAlerts.cartridgeSaveImported() == "已导入存档，旧存档已备份。")
    }
}

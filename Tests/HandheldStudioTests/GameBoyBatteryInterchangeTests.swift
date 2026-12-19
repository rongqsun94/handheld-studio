import Foundation
import Testing
@testable import HandheldStudio

@Suite(.serialized)
struct GameBoyBatteryInterchangeTests {
    @Test
    func portableClockFootersKeepPackedRegistersAndExpandLegacyTimestamp() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var footer = ClassicRTC.emptyMGBA(now: now.addingTimeInterval(-120))
        footer[8] = 7
        footer[28] = 7
        footer[24] = 10
        #expect(ClassicRTC.importMBC3Footer(footer, now: now) == footer)
        var legacyNative = footer
        legacyNative[24] = 0
        #expect(ClassicRTC.importMBC3Footer(Data(footer.prefix(44)), now: now) == legacyNative)

        let normalized = try #require(ClassicRTC.exportMBC3Footer(footer, now: now))
        #expect(normalized[4] == 12 && normalized[24] == 12)
        #expect(normalized[8] == 7 && normalized[28] == 7)
        #expect(normalized.suffix(8) == ClassicRTC.emptyMGBA(now: now).suffix(8))

        var withoutHostTime = footer
        withoutHostTime.replaceSubrange(40..<48, with: [0xff, 0xff, 0xff, 0x7f, 0xff, 0xff, 0xff, 0x7f])
        let anchored = try #require(ClassicRTC.importMBC3Footer(withoutHostTime, now: now))
        #expect(anchored[4] == 0 && anchored[24] == 0)
        #expect(anchored[8] == 7 && anchored[28] == 7)
        #expect(anchored.suffix(8) == normalized.suffix(8))

        footer[28] = 24
        #expect(ClassicRTC.importMBC3Footer(footer, now: now) == nil)
        #expect(ClassicRTC.importMBC3Footer(Data(footer.prefix(47)), now: now) == nil)
    }

    @Test(arguments: [false, true]) @MainActor
    func failedReopenRestoresBothSaveFilesAndEarlierBackups(hadEarlierBackups: Bool) async throws {
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let battery = folder.appending(path: "Game.sav")
        let clock = folder.appending(path: "Clock.rtc")
        let backup = folder.appending(path: "Before import.sav")
        let clockBackup = folder.appending(path: "Before import.rtc")
        try Data([1]).write(to: battery)
        try Data([2]).write(to: clock)
        if hadEarlierBackups {
            try Data([3]).write(to: backup)
            try Data([4]).write(to: clockBackup)
        }

        func failReopen() throws {
            #expect(try Data(contentsOf: battery) == Data([5]))
            #expect(try Data(contentsOf: clock) == Data([6]))
            #expect(try Data(contentsOf: backup) == Data([1]))
            #expect(try Data(contentsOf: clockBackup) == Data([2]))
            throw StudioError("Restart failed")
        }
        let transaction = GameBoyBatteryImport(battery: battery, clock: clock)
        await #expect(throws: StudioError.self) {
            try await transaction.replace(battery: Data([5]), clock: Data([6])) { try failReopen() }
        }
        #expect(try Data(contentsOf: battery) == Data([1]))
        #expect(try Data(contentsOf: clock) == Data([2]))
        if hadEarlierBackups {
            #expect(try Data(contentsOf: backup) == Data([3]))
            #expect(try Data(contentsOf: clockBackup) == Data([4]))
        } else {
            #expect(!FileManager.default.fileExists(atPath: backup.path))
            #expect(!FileManager.default.fileExists(atPath: clockBackup.path))
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".mbc3-import.json").path))
    }

    @Test @MainActor
    func failedGameBoyRollbackKeepsBothErrorsAndTheRecoveryJournal() async throws {
        let files = FileManager.default
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? files.removeItem(at: folder) }
        let battery = folder.appending(path: "Game.sav")
        let clock = folder.appending(path: "Clock.rtc")
        let backup = folder.appending(path: "Before import.sav")
        let clockBackup = folder.appending(path: "Before import.rtc")
        let journal = folder.appending(path: ".mbc3-import.json")
        let originals = [(battery, Data([1])), (clock, Data([2])), (backup, Data([3])), (clockBackup, Data([4]))]
        for (file, bytes) in originals { try bytes.write(to: file) }
        let transaction = GameBoyBatteryImport(battery: battery, clock: clock)

        do {
            let _: Void = try await transaction.replace(battery: Data([5]), clock: Data([6])) {
                try files.removeItem(at: clock)
                try files.createDirectory(at: clock, withIntermediateDirectories: false)
                throw POSIXError(.EIO)
            }
            Issue.record("The obstructed clock file should prevent rollback.")
        } catch let failure as GameBoyBatteryImport.RecoveryRequired {
            #expect((failure.cause as? POSIXError)?.code == .EIO)
            #expect(failure.rollbackError as? MacCartridgeSaveError == .unreadableSavedFile(name: "Clock.rtc"))
        }
        #expect(files.fileExists(atPath: journal.path))

        try files.removeItem(at: clock)
        try transaction.recoverInterruptedImport()
        for (file, bytes) in originals { #expect(try Data(contentsOf: file) == bytes) }
        #expect(!files.fileExists(atPath: journal.path))
    }

    @Test
    func interruptedSaveWriteRecoversOriginalPairBeforeLaunch() throws {
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let battery = folder.appending(path: "Game.sav")
        let clock = folder.appending(path: "Clock.rtc")
        let journal = folder.appending(path: ".mbc3-import.json")
        let original = ["battery": Data([1]), "clock": Data([2])]
        try JSONEncoder().encode(original).write(to: journal)
        try Data([9]).write(to: battery)
        try Data([2]).write(to: clock)
        let backup = folder.appending(path: "Before import.sav")
        try Data([1]).write(to: backup)

        try GameBoyBatteryImport(battery: battery, clock: clock).recoverInterruptedImport()
        #expect(try Data(contentsOf: battery) == original["battery"])
        #expect(try Data(contentsOf: clock) == original["clock"])
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        #expect(!FileManager.default.fileExists(atPath: journal.path))
    }
}

extension RuntimeTests {
    @Test(arguments: ["gb", "gbc"]) @MainActor
    func mGBAImportsExportsAndReopensGameBoyBatteryWithClock(_ titleExtension: String) async throws {
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let color = titleExtension == "gbc"
        let size = color ? 64 * 1024 : 32 * 1024
        let cartridge = folder.appending(path: "MBC3 probe.\(titleExtension)")
        try makeProbe(color: color).write(to: cartridge)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cartridge]))
        let battery = paths.classicBatteryURL(game)
        let clock = paths.classicClockURL(game)
        let saveDirectory = battery.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        let original = Data(repeating: 0x55, count: size)
        try original.write(to: battery)
        try clockAt(hour: 5).write(to: clock)

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        let exported = folder.appending(path: "Exported.sav")
        let source = folder.appending(path: "Legacy.sav")
        try await runtime.openInBackground(game)
        #expect(runtime.supportsMBC3BatteryExchange)
        let old = try await observed(in: runtime, export: exported, hour: 5)
        #expect(old.count == original.count)

        let legacySRAM = Data(repeating: 0x42, count: size)
        try (legacySRAM + clockAt(hour: 17).prefix(44)).write(to: source)
        let originalSession = try #require(runtime.snapshotSessionIdentity)
        try await cartridgeCommandBehindCoreGate(runtime) { try await runtime.importSave(from: source) }
        #expect(!runtime.paused && runtime.snapshotSessionIdentity != originalSession)
        #expect((try? SaveProfileAccess(saveDirectory)) == nil)
        let restored = try await observed(in: runtime, export: exported, hour: 17)
        #expect(restored[22] == 0x42)
        #expect(try Data(contentsOf: saveDirectory.appending(path: "Before import.sav")) == old)
        let savedClock = try Data(contentsOf: saveDirectory.appending(path: "Before import.rtc"))
        #expect(savedClock.count == 48 && savedClock[28] == 5)
        await #expect(throws: MacCartridgeSaveError.clockedExportOverwritesActiveSave) {
            try await runtime.exportSave(to: battery, includingGameBoyClock: true)
        }
        try await cartridgeCommandBehindCoreGate(runtime) {
            try await runtime.exportSave(to: exported, includingGameBoyClock: true)
        }
        let nativeExport = try Data(contentsOf: exported)
        #expect(nativeExport.count == size + 48)
        #expect(nativeExport.prefix(size) == restored)
        #expect(nativeExport[size + 8] == 17 && nativeExport[size + 28] == 17)
        #expect(nativeExport[size + 36] == 0x40)

        try await runtime.closeInBackground()
        try await runtime.openInBackground(game)
        _ = try await observed(in: runtime, export: exported, hour: 17)
        let rawSRAM = Data(repeating: 0x62, count: size)
        try rawSRAM.write(to: source)
        try await runtime.importSave(from: source)
        let kept = try await observed(in: runtime, export: exported, hour: 17)
        #expect(kept[22] == 0x62)

        var invalid = nativeExport
        invalid[size + 28] = 0xff
        try invalid.write(to: source)
        await #expect(throws: MacCartridgeSaveError.invalidGameBoyClock) { try await runtime.importSave(from: source) }
        #expect(try await observed(in: runtime, export: exported, hour: 17) == kept)

        try nativeExport.write(to: source)
        try await runtime.importSave(from: source)
        #expect(try await observed(in: runtime, export: exported, hour: 17) == restored)
    }

    @Test @MainActor
    func mGBAImportWithDamagedRecoveryJournalRetiresTheLiveSession() async throws {
        let files = FileManager.default
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let cartridge = folder.appending(path: "MBC3 probe.gb")
        try makeProbe(color: false).write(to: cartridge)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([cartridge]))
        let battery = paths.classicBatteryURL(game)
        let clock = paths.classicClockURL(game)
        let saveDirectory = battery.deletingLastPathComponent()
        let size = 32 * 1024
        try files.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0x55, count: size).write(to: battery)
        try clockAt(hour: 5).write(to: clock)

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try #require(runtime.supportsMBC3BatteryExchange && runtime.snapshotSessionIdentity != nil)
        let export = folder.appending(path: "Observed.sav")
        let liveBattery = try await observed(in: runtime, export: export, hour: 5)
        runtime.togglePause()
        try #require(runtime.paused)
        #expect((try? SaveProfileAccess(saveDirectory)) == nil)

        let source = folder.appending(path: "Import.sav")
        try (Data(repeating: 0x62, count: size) + clockAt(hour: 17)).write(to: source)
        let backup = saveDirectory.appending(path: "Before import.sav")
        // Let the real import path flush the paused core, then stop before creating a journal.
        try files.createDirectory(at: backup, withIntermediateDirectories: false)
        await #expect(throws: MacCartridgeSaveError.unreadableSavedFile(name: "Before import.sav")) {
            try await runtime.importSave(from: source)
        }
        try files.removeItem(at: backup)
        try #require(runtime.game?.id == game.id && runtime.paused)
        #expect(try Data(contentsOf: battery) == liveBattery)
        let activeClock = try Data(contentsOf: clock)
        try #require(activeClock.count == ClassicRTC.Format.mgba.byteCount)

        let journal = saveDirectory.appending(path: ".mbc3-import.json")
        let damagedJournal = Data("{".utf8)
        try damagedJournal.write(to: journal)
        do {
            try await runtime.importSave(from: source)
            Issue.record("The unreadable journal should retire the live core before importing.")
        } catch let failure as GameBoyBatteryImport.RecoveryRequired {
            #expect(failure.cause == nil)
            #expect(failure.rollbackError is DecodingError)
        }

        #expect(runtime.game == nil && runtime.snapshotSessionIdentity == nil)
        #expect(!runtime.isGameTransitionInProgress)
        #expect(try Data(contentsOf: journal) == damagedJournal)
        #expect(try Data(contentsOf: battery) == liveBattery)
        #expect(try Data(contentsOf: clock) == activeClock)
        #expect(!files.fileExists(atPath: backup.path))
        #expect(!files.fileExists(atPath: saveDirectory.appending(path: "Before import.rtc").path))
        _ = try SaveProfileAccess(saveDirectory)
    }

    @Test @MainActor
    func mGBAImportReopensAdoptedBatteryProfileUnderTheOriginalLock() async throws {
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let cartridge = folder.appending(path: "Adopted MBC3 probe.gbc")
        try makeProbe(color: true).write(to: cartridge)
        let library = Library(paths: paths)
        let base = try #require(try library.insert([cartridge]))
        var active = base
        active.classicSaveProfile = UUID()
        let size = 64 * 1024
        let baseBattery = Data(repeating: 0x23, count: size)
        let baseClock = clockAt(hour: 3)
        let activeBattery = Data(repeating: 0x55, count: size)
        let activeDirectory = paths.classicBatteryDirectory(active)
        let lockDirectory = paths.gameDirectory(base)
        try FileManager.default.createDirectory(at: activeDirectory, withIntermediateDirectories: true)
        try baseBattery.write(to: paths.classicBatteryURL(base))
        try baseClock.write(to: paths.classicClockURL(base))
        try activeBattery.write(to: paths.classicBatteryURL(active))
        try clockAt(hour: 5).write(to: paths.classicClockURL(active))

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(active)
        let exported = folder.appending(path: "Exported.sav")
        let before = try await observed(in: runtime, export: exported, hour: 5)
        let firstSession = try #require(runtime.snapshotSessionIdentity)
        runtime.togglePause()
        runtime.setSpeed(2)
        #expect(runtime.paused && runtime.speed == 2)

        let source = folder.appending(path: "Import.sav")
        let newBattery = Data(repeating: 0x42, count: size)
        try (newBattery + clockAt(hour: 17).prefix(44)).write(to: source)
        try await cartridgeCommandBehindCoreGate(runtime) { try await runtime.importSave(from: source) }

        #expect(runtime.snapshotSessionIdentity != firstSession)
        #expect(runtime.paused && runtime.speed == 2)
        #expect(runtime.game?.classicSaveProfile == active.classicSaveProfile)
        #expect(runtime.currentSaveDirectory?.path == activeDirectory.path)
        #expect((try? SaveProfileAccess(lockDirectory)) == nil)
        #expect(try Data(contentsOf: paths.classicBatteryURL(base)) == baseBattery)
        #expect(try Data(contentsOf: paths.classicClockURL(base)) == baseClock)
        #expect(!FileManager.default.fileExists(atPath: lockDirectory.appending(path: "Before import.sav").path))
        #expect(try Data(contentsOf: paths.classicBatteryURL(active)) == newBattery)
        #expect(try Data(contentsOf: activeDirectory.appending(path: "Before import.sav")) == before)
        #expect(try Data(contentsOf: activeDirectory.appending(path: "Before import.rtc"))[28] == 5)
        try await Task.sleep(for: .milliseconds(80))
        #expect(runtime.completedCoreFrames == 1)

        runtime.togglePause()
        let restored = try await observed(in: runtime, export: exported, hour: 17)
        #expect(restored[22] == 0x42)
    }

    private func clockAt(hour: UInt8) -> Data {
        var clock = ClassicRTC.emptyMGBA()
        clock[8] = hour
        clock[28] = hour
        clock[16] = 0x40
        clock[36] = 0x40
        return clock
    }

    @MainActor
    private func observed(in runtime: Runtime, export: URL, hour: UInt8) async throws -> Data {
        let timer = ContinuousClock()
        let deadline = timer.now + .seconds(3)
        repeat {
            try await runtime.exportSave(to: export)
            let battery = try Data(contentsOf: export)
            if battery[10] == hour, battery[11] == 0x99 { return battery }
            try await Task.sleep(for: .milliseconds(35))
        } while timer.now < deadline
        throw StudioError("The original guest did not read RTC hour \(hour).")
    }

    private func makeProbe(color: Bool) throws -> Data {
        let headerROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/rtc3test.gb")
        let header = try Data(contentsOf: headerROM)
        var rom = Data(repeating: 0, count: 32 * 1024)
        rom.replaceSubrange(0x100..<0x104, with: [0x00, 0xc3, 0x50, 0x01])
        rom.replaceSubrange(0x104..<0x134, with: header[0x104..<0x134])
        rom.replaceSubrange(0x134..<0x13e, with: "MBC3 CLOCK".utf8)
        rom[0x143] = color ? 0x80 : 0
        rom[0x147] = 0x10
        rom[0x149] = color ? 5 : 3
        rom[0x14d] = rom[0x134..<0x14d].reduce(UInt8(0)) { $0 &- $1 &- 1 }
        let probe: [UInt8] = [
            0xf3, 0x3e, 0x0a, 0xea, 0x00, 0x00,         // Enable SRAM and RTC.
            0xaf, 0xea, 0x00, 0x60, 0x3c, 0xea, 0x00, 0x60, // Latch the RTC.
            0x3e, 0x0a, 0xea, 0x00, 0x40, 0xfa, 0x00, 0xa0, 0x47, // Read hour.
            0xaf, 0xea, 0x00, 0x40,                     // Select SRAM bank zero.
            0x78, 0xea, 0x0a, 0xa0, 0x3e, 0x99, 0xea, 0x0b, 0xa0, // Store the hour and marker.
            0x18, 0xfe                                  // Wait for power-off.
        ]
        rom.replaceSubrange(0x150..<(0x150 + probe.count), with: probe)
        return rom
    }
}

private func makeGameBoyBatteryInterchangeFolder() throws -> URL {
    let path = FileManager.default.temporaryDirectory.appending(path: "GameBoyBattery-\(UUID())")
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    return path
}

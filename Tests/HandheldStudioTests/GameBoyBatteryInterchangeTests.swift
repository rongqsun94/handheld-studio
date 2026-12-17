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

    @Test
    func failedReopenRestoresBothSaveFilesAndEarlierBackups() throws {
        let folder = try makeGameBoyBatteryInterchangeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let battery = folder.appending(path: "Game.sav")
        let clock = folder.appending(path: "Clock.rtc")
        let backup = folder.appending(path: "Before import.sav")
        let clockBackup = folder.appending(path: "Before import.rtc")
        try Data([1]).write(to: battery)
        try Data([2]).write(to: clock)
        try Data([3]).write(to: backup)
        try Data([4]).write(to: clockBackup)

        #expect(throws: StudioError.self) {
            try GameBoyBatteryImport(battery: battery, clock: clock).replace(battery: Data([5]), clock: Data([6])) {
                #expect(try Data(contentsOf: battery) == Data([5]))
                #expect(try Data(contentsOf: clock) == Data([6]))
                #expect(try Data(contentsOf: backup) == Data([1]))
                #expect(try Data(contentsOf: clockBackup) == Data([2]))
                throw StudioError("Restart failed")
            }
        }
        #expect(try Data(contentsOf: battery) == Data([1]))
        #expect(try Data(contentsOf: clock) == Data([2]))
        #expect(try Data(contentsOf: backup) == Data([3]))
        #expect(try Data(contentsOf: clockBackup) == Data([4]))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: ".mbc3-import.json").path))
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
        defer { try? runtime.close() }
        let exported = folder.appending(path: "Exported.sav")
        let source = folder.appending(path: "Legacy.sav")
        try runtime.open(game)
        #expect(runtime.supportsMBC3BatteryExchange)
        let old = try await observed(in: runtime, export: exported, hour: 5)
        #expect(old.count == original.count)

        let legacySRAM = Data(repeating: 0x42, count: size)
        try (legacySRAM + clockAt(hour: 17).prefix(44)).write(to: source)
        try runtime.importSave(from: source)
        let restored = try await observed(in: runtime, export: exported, hour: 17)
        #expect(restored[22] == 0x42)
        #expect(try Data(contentsOf: saveDirectory.appending(path: "Before import.sav")) == old)
        let savedClock = try Data(contentsOf: saveDirectory.appending(path: "Before import.rtc"))
        #expect(savedClock.count == 48 && savedClock[28] == 5)
        #expect(throws: StudioError.self) { try runtime.exportSave(to: battery, includingGameBoyClock: true) }
        try runtime.exportSave(to: exported, includingGameBoyClock: true)
        let nativeExport = try Data(contentsOf: exported)
        #expect(nativeExport.count == size + 48)
        #expect(nativeExport.prefix(size) == restored)
        #expect(nativeExport[size + 8] == 17 && nativeExport[size + 28] == 17)
        #expect(nativeExport[size + 36] == 0x40)

        try runtime.close()
        try runtime.open(game)
        _ = try await observed(in: runtime, export: exported, hour: 17)
        let rawSRAM = Data(repeating: 0x62, count: size)
        try rawSRAM.write(to: source)
        try runtime.importSave(from: source)
        let kept = try await observed(in: runtime, export: exported, hour: 17)
        #expect(kept[22] == 0x62)

        var invalid = nativeExport
        invalid[size + 28] = 0xff
        try invalid.write(to: source)
        #expect(throws: StudioError.self) { try runtime.importSave(from: source) }
        #expect(try await observed(in: runtime, export: exported, hour: 17) == kept)

        try nativeExport.write(to: source)
        try runtime.importSave(from: source)
        #expect(try await observed(in: runtime, export: exported, hour: 17) == restored)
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
            try runtime.exportSave(to: export)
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

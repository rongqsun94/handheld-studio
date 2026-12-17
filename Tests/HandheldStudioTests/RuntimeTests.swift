import AppKit
import CryptoKit
import RetroBridge
import Testing
@testable import HandheldStudio

@Suite(.serialized)
struct RuntimeTests {
    @Test @MainActor
    func attachedGbaSaveUsesAWorkingCopyAcrossLibraryRestarts() async throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/fixtures", isDirectory: true)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("handheld-slot2-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([fixtures.appendingPathComponent("quina.nds")]))
        let gba = fixtures.appendingPathComponent("varooom-3d.gba")
        let hasWritableCore = (try? paths.core(Slot2Cartridge.saveCore)) != nil
        let original = folder.appendingPathComponent("original.sav")
        let contents = Data(repeating: 0x47, count: 32768)
        try contents.write(to: original)
        try library.attachSlot2(rom: gba, save: hasWritableCore ? original : nil, to: game)

        let reopened = Library(paths: paths)
        let attached = try #require(reopened.selection)
        let cartridge = try #require(attached.slot2)
        #expect(cartridge.rom == gba)
        #expect(cartridge.hasSave == hasWritableCore)
        let runtime = Runtime(paths: paths)
        defer { try? runtime.close() }
        try runtime.open(attached)
        #expect(runtime.supportsSnapshots != hasWritableCore)
        try await Task.sleep(for: .milliseconds(500))
        #expect(runtime.video.frame?.touch != nil)
        try runtime.close()
        #expect(try Data(contentsOf: original) == contents)
        if hasWritableCore {
            #expect(try Data(contentsOf: paths.slot2Save(attached, cartridge: cartridge)) == contents)
        }
        try reopened.ejectSlot2(from: attached)
        #expect(reopened.selection?.slot2 == nil)
    }

    @Test @MainActor
    func gameBoyLinkKeepsBatteryFilesAndRejectsWrongSizeImports() async throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/fixtures", isDirectory: true)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("handheld-gb-link-test-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let first = try #require(try library.insert([fixtures.appendingPathComponent("conways-conquerors.gbc")]))
        let second = try #require(try library.insert([fixtures.appendingPathComponent("rtc3test.gb")]))
        let solo = paths.gameDirectory(first).appendingPathComponent("Game.sav")
        try FileManager.default.createDirectory(at: solo.deletingLastPathComponent(), withIntermediateDirectories: true)
        let battery = Data(repeating: 0xff, count: 8 * 1024)
        try battery.write(to: solo)
        let runtime = Runtime(paths: paths)
        defer { try? runtime.close() }

        let link = CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil)
        try runtime.open(first, link: link)
        try await Task.sleep(for: .milliseconds(250))
        let frame = try #require(runtime.video.frame)
        #expect(frame.full.width == 320 && frame.full.height == 144)
        #expect(frame.top?.width == 160 && frame.touch?.width == 160)
        #expect(!runtime.supportsSnapshots)
        #expect(!runtime.supportsCheats)
        try runtime.close()

        let linkFolder = paths.linkDirectory(.gameBoy, first, with: second)
        let linkedBattery = linkFolder.appendingPathComponent("Player 1.sav")
        let linkedClock = linkFolder.appendingPathComponent("Player 2.rtc")
        let saved = try Data(contentsOf: linkedBattery)
        #expect(saved.count == battery.count)
        #expect(try !Data(contentsOf: linkedClock).isEmpty)
        #expect(try Data(contentsOf: solo) == battery)

        let wrongSize = folder.appendingPathComponent("truncated.sav")
        try Data([0]).write(to: wrongSize)
        let invalid = CableLinkRequest(opponent: second, firstSave: wrongSize, secondSave: nil)
        #expect(throws: StudioError.self) { try runtime.open(first, link: invalid) }
        #expect(runtime.game == nil)
        #expect(try Data(contentsOf: linkedBattery) == saved)
        try runtime.open(first, link: link)
        try runtime.close()
    }

    @Test @MainActor
    func gameBoyClockFollowsLinkAdoptionAndColdBoot() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "handheld-clock-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let paths = StudioPaths(data: root.appending(path: "Studio"))
        let library = Library(paths: paths)
        let code = try makeMBC3ClockProbe()
        let firstROM = root.appending(path: "First.gb")
        let secondROM = root.appending(path: "Second.gb")
        try code.write(to: firstROM)
        try code.write(to: secondROM)
        let first = try #require(try library.insert([firstROM]))
        let second = try #require(try library.insert([secondROM]))
        let now = Date.now
        let battery = Data(repeating: 0xff, count: 8192)
        var originals: [UUID: Data] = [:]
        for (game, hour) in [(first, UInt8(6)), (second, UInt8(21))] {
            var clock = ClassicRTC.emptyMGBA(now: now)
            clock[8] = hour
            clock[28] = hour
            try files.createDirectory(at: paths.gameDirectory(game), withIntermediateDirectories: true)
            try battery.write(to: paths.classicBatteryURL(game))
            try clock.write(to: paths.classicClockURL(game))
            originals[game.id] = clock
        }
        let firstClockBeforeImport = try #require(originals[first.id])
        let pendingClockImport = ["battery": battery, "clock": firstClockBeforeImport]
        let journal = paths.classicBatteryDirectory(first).appending(path: ".mbc3-import.json")
        try JSONEncoder().encode(pendingClockImport).write(to: journal)
        var interruptedClock = firstClockBeforeImport
        interruptedClock[8] = 15
        interruptedClock[28] = 15
        try interruptedClock.write(to: paths.classicClockURL(first))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }
        func observedHour(_ phase: String, secondPlayer: Bool = false, after oldValue: UInt8 = .max) async throws -> UInt8 {
            let export = root.appending(path: "Observed.sav")
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(3)
            var value: UInt8
            repeat {
                try runtime.exportSave(to: export, secondPlayer: secondPlayer)
                value = try Data(contentsOf: export)[10]
                if value < 24, value != oldValue { return value }
                try await Task.sleep(for: .milliseconds(35))
            } while clock.now < deadline
            throw StudioError("The diagnostic cartridge did not report a fresh RTC hour during \(phase). Last value \(value).")
        }

        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil))
        #expect(try await observedHour("linked player 1") == 6)
        #expect(try await observedHour("linked player 2", secondPlayer: true) == 21)
        #expect(!files.fileExists(atPath: journal.path))
        try runtime.close()
        let linkFolder = paths.linkDirectory(.gameBoy, first, with: second)
        let firstClock = try Data(contentsOf: linkFolder.appending(path: "Player 1.rtc"))
        let secondClock = try Data(contentsOf: linkFolder.appending(path: "Player 2.rtc"))
        #expect(firstClock.count == 32 && secondClock.count == 32)

        // Adopt a change in the RTC even when the game wrote identical SRAM.
        try battery.write(to: linkFolder.appending(path: "Player 1.sav"))
        try battery.write(to: linkFolder.appending(path: "Player 2.sav"))
        let sizes: [CableSaveSide: Int] = [.player1: 8192, .player2: 8192]
        let linkedSecondClock = linkFolder.appending(path: "Player 2.rtc")
        try Data([0]).write(to: linkedSecondClock)
        #expect(throws: StudioError.self) {
            try library.adoptCableSaves(first: first, second: second, sides: [.player1, .player2], expectedSizes: sizes)
        }
        #expect(library.games.allSatisfy { $0.classicSaveProfile == nil })
        try secondClock.write(to: linkedSecondClock)
        try library.adoptCableSaves(first: first, second: second, sides: [.player1, .player2], expectedSizes: sizes)
        let reopened = Library(paths: paths)
        let adoptedFirst = try #require(reopened.games.first { $0.id == first.id })
        let adoptedSecond = try #require(reopened.games.first { $0.id == second.id })
        for (original, adopted, hour) in [(first, adoptedFirst, UInt8(7)), (second, adoptedSecond, UInt8(22))] {
            #expect(try Data(contentsOf: paths.classicClockURL(adopted)).count == 48)
            try runtime.open(adopted)
            #expect(try await observedHour(adopted.title) == hour)
            try runtime.close()
            #expect(try Data(contentsOf: paths.classicClockURL(original)) == originals[original.id])
        }
        #expect(try Data(contentsOf: linkFolder.appending(path: "Player 1.rtc")) == firstClock)
        #expect(try Data(contentsOf: linkedSecondClock) == secondClock)

        try reopened.selectCableSaves(.previous, first: adoptedFirst, second: adoptedSecond)
        let restored = try #require(reopened.games.first { $0.id == first.id })
        let selectedSecond = try #require(reopened.games.first { $0.id == second.id })
        try runtime.open(restored)
        #expect(try await observedHour("previous") == 6)
        try runtime.close()
        try reopened.selectCableSaves(.adopted, first: restored, second: selectedSecond)
        let selectedAgain = try #require(reopened.games.first { $0.id == first.id })
        try runtime.open(selectedAgain)
        #expect(try await observedHour("adopted again", after: 7) == 8)
        try runtime.close()

        // Profiles created before clock adoption used the original clock path.
        var legacy = restored
        legacy.classicSaveProfile = UUID()
        try files.createDirectory(at: paths.classicBatteryDirectory(legacy), withIntermediateDirectories: true)
        try battery.write(to: paths.classicBatteryURL(legacy))
        let baseClock = try Data(contentsOf: paths.classicClockURL(restored))
        try runtime.open(legacy)
        #expect(try await observedHour("legacy profile") == 7)
        try runtime.close()
        #expect(try Data(contentsOf: paths.classicClockURL(legacy))[28] == 8)
        #expect(try Data(contentsOf: paths.classicClockURL(restored)) == baseClock)
    }

    private func makeMBC3ClockProbe() throws -> Data {
        let diagnostic = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/rtc3test.gb")
        let header = try Data(contentsOf: diagnostic)
        var rom = Data(repeating: 0, count: 32 * 1024)
        rom.replaceSubrange(0x100..<0x104, with: [0x00, 0xc3, 0x50, 0x01])  // NOP, JP $0150
        rom.replaceSubrange(0x104..<0x134, with: header[0x104..<0x134])     // Standard boot logo
        rom.replaceSubrange(0x134..<0x13c, with: "HHRTC QA".utf8)
        rom[0x147] = 0x10  // MBC3, timer and battery-backed RAM
        rom[0x149] = 2     // 8 KiB cartridge RAM
        rom[0x14d] = rom[0x134..<0x14d].reduce(UInt8(0)) { $0 &- $1 &- 1 }
        let latch: [UInt8] = [0xaf, 0xea, 0x00, 0x60, 0x3c, 0xea, 0x00, 0x60]
        let selectHour: [UInt8] = [0x3e, 0x0a, 0xea, 0x00, 0x40]
        var instructions: [UInt8] = [0xf3, 0x3e, 0x0a, 0xea, 0x00, 0x00]  // DI, enable RAM and RTC
        instructions += latch
        instructions += selectHour
        instructions += [
            0xfa, 0x00, 0xa0, 0x47,  // Read the latched hour into B
            0xaf, 0xea, 0x00, 0x40,  // Select SRAM bank zero
            0x78, 0xea, 0x0a, 0xa0,  // Export the observed hour at SRAM offset 10
        ]
        instructions += selectHour
        instructions += [0x78, 0x3c, 0xea, 0x00, 0xa0]  // Advance the RTC by one hour
        instructions += latch
        instructions += [0x18, 0xfe]  // Idle
        rom.replaceSubrange(0x150..<(0x150 + instructions.count), with: instructions)
        return rom
    }

    @Test @MainActor
    func gameBoyInfraredKeepsBothLinkSavesWhenSwitchingFromCable() throws {
        let files = FileManager.default
        let fixtures = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures")
        let folder = files.temporaryDirectory.appending(path: "handheld-gbc-infrared-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let firstROM = fixtures.appending(path: "conways-conquerors.gbc")
        let secondROM = folder.appending(path: "Second.gbc")
        try files.copyItem(at: firstROM, to: secondROM)
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let first = try #require(try library.insert([firstROM]))
        let second = try #require(try library.insert([secondROM]))
        let mono = try #require(try library.insert([fixtures.appending(path: "dmg-acid2.gb")]))
        #expect(mono.platform == .gb)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil))
        #expect(!runtime.linkedByInfrared)
        try runtime.close()
        let saveFolder = paths.linkDirectory(.gameBoy, first, with: second)
        let firstSave = try Data(contentsOf: saveFolder.appending(path: "Player 1.sav"))
        let secondSave = try Data(contentsOf: saveFolder.appending(path: "Player 2.sav"))
        #expect(!firstSave.isEmpty && !secondSave.isEmpty)

        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil,
                                                       infraredOnly: true))
        #expect(runtime.linkedByInfrared)
        #expect(runtime.linkedGame == second)
        #expect(runtime.currentSaveDirectory == saveFolder)
        let firstExport = folder.appending(path: "First.sav")
        let secondExport = folder.appending(path: "Second.sav")
        try runtime.exportSave(to: firstExport)
        try runtime.exportSave(to: secondExport, secondPlayer: true)
        #expect(try Data(contentsOf: firstExport) == firstSave)
        #expect(try Data(contentsOf: secondExport) == secondSave)

        let invalid = CableLinkRequest(opponent: mono, firstSave: nil, secondSave: nil, infraredOnly: true)
        #expect(throws: StudioError.self) { try runtime.open(first, link: invalid) }
        #expect(runtime.linkedByInfrared && runtime.linkedGame == second)
        try runtime.close()
        #expect(!runtime.linkedByInfrared)
    }

    @Test @MainActor
    func gameBoyPrinterUsesCartridgeSaveAndIsolatesCoreClock() throws {
        let files = FileManager.default
        let fixtures = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures")
        let data = files.temporaryDirectory.appending(path: "handheld-printer-\(UUID())")
        defer { try? files.removeItem(at: data) }
        let paths = StudioPaths(data: data)
        let library = Library(paths: paths)
        let batteryGame = try #require(try library.insert([fixtures.appending(path: "conways-conquerors.gbc")]))
        let clockGame = try #require(try library.insert([fixtures.appending(path: "rtc3test.gb")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        try runtime.open(batteryGame)
        #expect(runtime.supportsInputReplay && !runtime.supportsGameBoyPrinter)
        try runtime.close()
        let save = paths.gameDirectory(batteryGame).appending(path: "Game.sav")
        let originalSave = try Data(contentsOf: save)
        #expect(!originalSave.isEmpty)

        try runtime.open(batteryGame, printer: true)
        #expect(runtime.supportsGameBoyPrinter && runtime.gameBoyPrinterConnected && !runtime.supportsSnapshots)
        let imported = data.appending(path: "Printer SRAM.sav")
        try runtime.exportSave(to: imported)
        #expect(try Data(contentsOf: imported) == originalSave)
        try runtime.setGameBoyPrinterConnected(false)
        #expect(!runtime.gameBoyPrinterConnected)
        try runtime.setGameBoyPrinterConnected(true)
        runtime.reset()
        #expect(runtime.gameBoyPrinterConnected)
        try runtime.close()
        #expect(try Data(contentsOf: save) == originalSave)

        try runtime.open(clockGame)
        try runtime.close()
        let normalClock = paths.gameDirectory(clockGame).appending(path: "Clock.rtc")
        let printerClock = paths.gameDirectory(clockGame).appending(path: "Printer Clock.rtc")
        let originalClock = try Data(contentsOf: normalClock)
        #expect(!originalClock.isEmpty)
        try runtime.open(clockGame, printer: true)
        try runtime.close()
        #expect(try Data(contentsOf: normalClock) == originalClock)
        #expect(try !Data(contentsOf: printerClock).isEmpty)
        #expect(!runtime.gameBoyPrinterConnected && runtime.gameBoyPrints.isEmpty)
    }

    @Test @MainActor
    func gbaWirelessReusesPairSavesAndPresentsTwoCanvases() async throws {
        let files = FileManager.default
        let fixtures = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures")
        let folder = files.temporaryDirectory.appending(path: "handheld-gba-wireless-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let firstROM = fixtures.appending(path: "varooom-3d.gba")
        let secondROM = folder.appending(path: "Second.gba")
        try files.copyItem(at: firstROM, to: secondROM)
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let first = try #require(try library.insert([firstROM]))
        let second = try #require(try library.insert([secondROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil))
        #expect(!runtime.linkedByGBAWireless)
        try runtime.close()
        let saves = paths.linkDirectory(.gameBoyAdvance, first, with: second)
        let firstSave = try Data(contentsOf: saves.appending(path: "Player 1.sav"))
        let secondSave = try Data(contentsOf: saves.appending(path: "Player 2.sav"))
        #expect(firstSave.count == 128 * 1024 && secondSave.count == 128 * 1024)

        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil,
                                                       wirelessAdapter: true))
        #expect(runtime.linkedByGBAWireless && runtime.linkedGame == second)
        #expect(runtime.currentSaveDirectory == saves)
        #expect(!runtime.supportsSnapshots)
        let firstCopy = folder.appending(path: "First.sav")
        let secondCopy = folder.appending(path: "Second.sav")
        try runtime.exportSave(to: firstCopy)
        try runtime.exportSave(to: secondCopy, secondPlayer: true)
        #expect(try Data(contentsOf: firstCopy) == firstSave)
        #expect(try Data(contentsOf: secondCopy) == secondSave)

        try await Task.sleep(for: .milliseconds(300))
        let frame = try #require(runtime.video.frame)
        #expect(frame.full.width == 480 && frame.full.height == 160)
        #expect(frame.top?.width == 240 && frame.touch?.width == 240)
        try runtime.close()
        #expect(!runtime.linkedByGBAWireless)
    }

    @Test @MainActor
    func cheatEditsSurviveReopenAndStayWithTheExactROM() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let source = root.appending(path: ".build/fixtures/varooom-3d.gba")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-cheats-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rom = folder.appending(path: "Test.gba")
        let original = try Data(contentsOf: source)
        try original.write(to: rom)
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        defer { try? runtime.close() }

        let code = GameCheat(name: "Preserved test code", code: "3203FFFF 0001", enabled: false)
        try runtime.open(game)
        #expect(runtime.supportsCheats)
        try runtime.saveCheats([code])
        var invalid = code
        invalid.code = "3210 invalid"
        #expect(throws: StudioError.self) { try runtime.saveCheats([invalid]) }
        #expect(runtime.cheats == [code])
        try runtime.close()

        var amended = original
        amended.append(0)
        try amended.write(to: rom)
        try runtime.open(game)
        #expect(runtime.cheats.isEmpty)
        try runtime.close()
        try original.write(to: rom)
        try runtime.open(game)
        #expect(runtime.cheats == [code])
        try runtime.saveCheats([])
        try runtime.close()
        try runtime.open(game)
        #expect(runtime.cheats.isEmpty)
    }

    @Test @MainActor
    func loadsStockMGBAStatesAfterInstallingReversibleCheats() throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures", directoryHint: .isDirectory)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-core-upgrade-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let core = try paths.core("mgba_libretro.dylib")
        let coreID = SHA256.hash(data: try Data(contentsOf: core)).description
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        defer { try? runtime.close() }
        try FileManager.default.createDirectory(at: paths.system, withIntermediateDirectories: true)

        for file in ["dmg-acid2.gb", "conways-conquerors.gbc", "varooom-3d.gba"] {
            let rom = fixtures.appending(path: file)
            let game = try #require(try library.insert([rom]))
            let directory = paths.gameDirectory(game)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bytes: Data
            do {
                var error = [CChar](repeating: 0, count: 1024)
                let stock = try #require(rb_create(core.path, rom.path, paths.system.path, directory.path, &error, error.count))
                defer { rb_destroy(stock) }
                for _ in 0..<15 { try #require(rb_run(stock)) }
                let size = rb_state_size(stock)
                try #require(size > 0)
                var state = Data(count: size)
                try #require(state.withUnsafeMutableBytes { rb_save_state(stock, $0.baseAddress, size) })
                bytes = state
            }
            let legacy = Snapshot(coreID: coreID,
                                  romID: SHA256.hash(data: try Data(contentsOf: rom)).description,
                                  date: .now, bytes: bytes, preview: nil)
            try JSONEncoder().encode(legacy).write(to: directory.appending(path: "Slot 1.state"))
            try runtime.open(game)
            #expect(runtime.supportsCheats)
            #expect(runtime.slots.map(\.id) == [1])
            try runtime.loadSnapshot(1)
            try runtime.close()
        }
    }

    @Test @MainActor
    func importedHomebrewRunsAcrossFiveInAppPlatforms() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let fixtures = directory.appendingPathComponent(".build/fixtures", isDirectory: true)
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("handheld-studio-test-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let cases: [(String, Platform, Int, Int)] = [
            ("dmg-acid2.gb", .gb, 160, 144),
            ("conways-conquerors.gbc", .gbc, 160, 144),
            ("varooom-3d.gba", .gba, 240, 160),
            ("quina.nds", .ds, 256, 384),
            ("2048-3ds.3dsx", .threeDS, 400, 480),
        ]
        let paths = StudioPaths(data: temporary)
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        defer { try? runtime.close() }

        for (file, platform, width, height) in cases {
            let game = try #require(try library.insert([fixtures.appendingPathComponent(file)]))
            #expect(game.platform == platform)
            try runtime.open(game)
            try await Task.sleep(for: .milliseconds(750))
            let hasEnhancedCore = platform.romPlatform.optionalCoreName.map { (try? paths.core($0)) != nil } ?? false
            #expect(runtime.supportsCheats == (platform == .ds || hasEnhancedCore))
            let frame = try #require(runtime.video.frame)
            #expect(frame.full.width == width)
            #expect(frame.full.height == height)
            if platform == .ds || platform == .threeDS {
                #expect(frame.top != nil)
                #expect(frame.touch != nil)
            }

            runtime.setSpeed(2)
            #expect(runtime.speed == 2)
            runtime.setSpeed(1)
            if platform != .threeDS {
                for _ in 0..<8 where !runtime.historyAvailable {
                    try await Task.sleep(for: .milliseconds(200))
                }
                #expect(runtime.rewindOneCheckpoint())
            } else {
                #expect(runtime.supportsSnapshots == hasEnhancedCore)
                #expect(!runtime.rewindOneCheckpoint())
            }
            runtime.togglePause()
            #expect(runtime.paused)
            if runtime.supportsSnapshots {
                try runtime.saveSnapshot(1)
                let slot = try #require(runtime.slots.first)
                #expect(slot.preview != nil)
                try runtime.loadSnapshot(1)
            }
            let screenshot = temporary.appendingPathComponent("\(platform.rawValue).png")
            try runtime.screenshot(to: screenshot)
            #expect(NSImage(contentsOf: screenshot) != nil)
            if platform == .gba {
                let backup = temporary.appendingPathComponent("GBA.sav")
                try runtime.exportSave(to: backup)
                #expect(try Data(contentsOf: backup).count > 0)
                try runtime.importSave(from: backup)
                try runtime.close()
                try runtime.open(game)
                #expect(runtime.slots.contains { $0.id == 1 })
            }
            try library.markPlayed(game)
            try runtime.close()
            #expect(runtime.video.frame == nil)
        }
        let reopened = Library(paths: paths)
        #expect(reopened.games.count == cases.count)
        #expect(reopened.games.allSatisfy { $0.lastPlayed != nil })
    }
}

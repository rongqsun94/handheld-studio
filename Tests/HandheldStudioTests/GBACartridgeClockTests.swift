import AppKit
import Testing
@testable import HandheldStudio

@Suite(.serialized)
struct GBACartridgeClockTests {
    @Test @MainActor
    func gbaCartridgeRTCWritesSurviveSaveExportAndColdStart() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "Handheld-GBA-RTC-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }

        try makeClockProbes(in: folder)

        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let expectedFlash = makeFlash()
        let date = [UInt8(0x21), 0x06, 0x02, 0x03]
        let freshCalendar = date + [0x19, 0x14]

        for profile in ["AXVJ", "AXPJ", "BPEJ"] {
            let game = try #require(try library.insert([folder.appending(path: "\(profile)-rtc.gba")]))
            let runtime = Runtime(paths: paths)
            runtime.muted = true
            defer { try? runtime.close() }
            try runtime.open(game)
            let fresh = try await observe(runtime, control: 0x40, calendar: freshCalendar, phase: "\(profile) fresh")
            #expect((0x20...0x39).contains(fresh[7]))
            if profile == "AXVJ" {
                runtime.reset()
                try await Task.sleep(for: .milliseconds(100))
                _ = try await observe(runtime, control: 0x40, calendar: freshCalendar, phase: "\(profile) soft reset")
            }
            let export = folder.appending(path: "\(profile)-export.sav")
            try runtime.exportSave(to: export)
            let exported = try Data(contentsOf: export)
            let originalClock = try verifySave(exported, flash: expectedFlash, control: 0x40, calendar: freshCalendar)
            try runtime.close()

            let destination = paths.classicBatteryURL(game)
            let saved = try Data(contentsOf: destination)
            _ = try verifySave(saved, flash: expectedFlash, control: 0x40, calendar: freshCalendar)
            if profile == "AXVJ" { try await Task.sleep(for: .milliseconds(1_200)) }
            let reopened = Library(paths: paths)
            let reselected = try #require(reopened.games.first { $0.id == game.id })
            let cold = Runtime(paths: paths)
            cold.muted = true
            defer { try? cold.close() }
            try cold.open(reselected)
            let restored = try await observe(cold, control: 0x40, calendar: freshCalendar, phase: "\(profile) cold start")
            if profile == "AXVJ" { #expect(restored[7] > fresh[7]) }
            try cold.close()

            if profile == "BPEJ" {
                try await verifyTimeAndControlWrites(in: cold, game: reselected, save: destination, folder: folder,
                                                     startingClock: originalClock, date: date)
                try await verifyLegacyImports(in: cold, game: reselected, save: destination, folder: folder)
            }
        }
    }

    @Test @MainActor
    func gbaLinkedCartridgeClocksFollowProgressAcrossSessions() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "Handheld-GBA-Link-RTC-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        try makeClockProbes(in: folder, linked: true)

        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let first = try #require(try library.insert([folder.appending(path: "AXVJ-rtc-link.gba")]))
        let second = try #require(try library.insert([folder.appending(path: "BPEJ-rtc-link.gba")]))
        let firstDate: [UInt8] = [0x21, 0x06, 0x02, 0x03]
        let secondDate: [UInt8] = [0x22, 0x03, 0x05, 0x06]
        let players = [
            (game: first, flash: makeFlash(), initial: firstDate + [0x19, 0x14],
             updated: firstDate + [0x21, 0x34], control: UInt8(0x48)),
            (game: second, flash: makeFlash(firstBank: 0x5c, secondBank: 0x17), initial: secondDate + [0x08, 0x32],
             updated: secondDate + [0x05, 0x56], control: UInt8(0x08)),
        ]
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }

        var originals: [Data] = []
        for player in players {
            try runtime.open(player.game)
            _ = try await observe(runtime, control: 0x40, calendar: player.initial, phase: "solo \(player.game.title)",
                                  linkProbe: true)
            try runtime.close()
            let save = try Data(contentsOf: paths.classicBatteryURL(player.game))
            _ = try verifySave(save, flash: player.flash, control: 0x40, calendar: player.initial)
            originals.append(save)
        }

        let linkDirectory = paths.linkDirectory(.gameBoyAdvance, first, with: second)
        let linkSaves = players.indices.map { linkDirectory.appending(path: "Player \($0 + 1).sav") }
        // Previous releases could preserve linked Flash while dropping the cartridge clock.
        // Exercise both an absent link save and a previously written Flash-only link save.
        try files.createDirectory(at: linkDirectory, withIntermediateDirectories: true)
        var linkedFlashes = players.map(\.flash)
        linkedFlashes[1][0x126] = 0x69
        try linkedFlashes[1].write(to: linkSaves[1], options: .atomic)
        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil))
        var linkedExports: [Data] = []
        for (index, player) in players.enumerated() {
            _ = try await observe(runtime, control: player.control, calendar: player.updated,
                                  phase: "wired player \(index + 1)", linkProbe: true, secondPlayer: index == 1)
            let url = folder.appending(path: "Player \(index + 1) Export.sav")
            try runtime.exportSave(to: url, secondPlayer: index == 1)
            let exported = try Data(contentsOf: url)
            _ = try verifySave(exported, flash: linkedFlashes[index], control: player.control, calendar: player.updated)
            linkedExports.append(exported)
        }
        try runtime.close()

        #expect(try linkSaves.map { try Data(contentsOf: $0) } == linkedExports)
        try runtime.open(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil,
                                                       wirelessAdapter: true))
        #expect(runtime.linkedByGBAWireless)
        for (index, player) in players.enumerated() {
            _ = try await observe(runtime, control: player.control, calendar: player.updated,
                                  phase: "wireless reopen player \(index + 1)", linkProbe: true, secondPlayer: index == 1)
        }
        try runtime.close()
        #expect(try linkSaves.map { try Data(contentsOf: $0) } == linkedExports)

        let sizes: [CableSaveSide: Int] = [.player1: try runtime.classicBatterySize(for: first),
                                          .player2: try runtime.classicBatterySize(for: second)]
        #expect(linkedExports[0].prefix(ClassicBattery.gbaLinkSize) == originals[0].prefix(ClassicBattery.gbaLinkSize))
        try library.adoptCableSaves(first: first, second: second, sides: [.player1], expectedSizes: sizes)
        let clockOnly = try #require(library.games.first { $0.id == first.id })
        #expect(try Data(contentsOf: paths.classicBatteryURL(clockOnly)) == linkedExports[0])
        #expect(try Data(contentsOf: paths.classicBatteryURL(second)) == originals[1])
        try library.selectCableSaves(.previous, first: clockOnly, second: second)
        try library.adoptCableSaves(first: first, second: second, sides: [.player1, .player2], expectedSizes: sizes)
        let reopened = Library(paths: paths)
        let adoptedFirst = try #require(reopened.games.first { $0.id == first.id })
        let adoptedSecond = try #require(reopened.games.first { $0.id == second.id })
        #expect(adoptedFirst.classicSaveProfile != nil && adoptedSecond.classicSaveProfile != nil)
        let cold = Runtime(paths: paths)
        cold.muted = true
        defer { try? cold.close() }
        for selection in [CableSaveSelection.adopted, .previous, .adopted] {
            let currentFirst = try #require(reopened.games.first { $0.id == first.id })
            let currentSecond = try #require(reopened.games.first { $0.id == second.id })
            try reopened.selectCableSaves(selection, first: currentFirst, second: currentSecond)
            for (index, player) in players.enumerated() {
                let game = try #require(reopened.games.first { $0.id == player.game.id })
                let adopted = selection == .adopted
                let expected = adopted ? linkedExports[index] : originals[index]
                #expect(try Data(contentsOf: paths.classicBatteryURL(game)) == expected)
                try cold.open(game)
                _ = try await observe(cold, control: adopted ? player.control : 0x40,
                                      calendar: adopted ? player.updated : player.initial,
                                      phase: "\(selection) player \(index + 1)", linkProbe: true)
                try cold.close()
                #expect(try Data(contentsOf: paths.classicBatteryURL(player.game)) == originals[index])
            }
        }
        #expect(try linkSaves.map { try Data(contentsOf: $0) } == linkedExports)
    }

    private func makeClockProbes(in folder: URL, linked: Bool = false) throws {
        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        generator.arguments = ["Tests/gba-flash-behavior.py", linked ? "--build-link-rtc-probe" : "--build-rtc-probe",
                               folder.path]
        try generator.run()
        generator.waitUntilExit()
        try #require(generator.terminationStatus == 0)
    }

    @MainActor
    private func verifyTimeAndControlWrites(in runtime: Runtime, game: Game, save: URL, folder: URL,
                                            startingClock: Data, date: [UInt8]) async throws {
        let fullTime = date + [0x15, 0x04]
        let timeImport = folder.appending(path: "Time input.sav")
        let timeFlash = makeFlash(mode: 0x51)
        try (timeFlash + startingClock).write(to: timeImport)
        try runtime.open(game)
        try runtime.importSave(from: timeImport)
        _ = try await observe(runtime, control: 0x48, calendar: fullTime, phase: "TIME write after import")
        let export = folder.appending(path: "Time output.sav")
        try runtime.exportSave(to: export)
        _ = try verifySave(Data(contentsOf: export), flash: timeFlash, control: 0x48, calendar: fullTime)
        try runtime.close()
        let timeClock = try verifySave(Data(contentsOf: save), flash: timeFlash, control: 0x48, calendar: fullTime)
        try runtime.open(game)
        _ = try await observe(runtime, control: 0x48, calendar: fullTime, phase: "TIME cold start")
        try runtime.close()

        let controlImport = folder.appending(path: "Control input.sav")
        let controlFlash = makeFlash(mode: 0x52)
        try (controlFlash + timeClock).write(to: controlImport)
        try runtime.open(game)
        try runtime.importSave(from: controlImport)
        // The RTC reports 3 PM with the PM bit set while its desktop save stores 15 hours.
        let halfDayTime = date + [0x83, 0x04]
        _ = try await observe(runtime, control: 0x08, calendar: halfDayTime, phase: "control-only write after import")
        let timer = ContinuousClock()
        let deadline = timer.now + .seconds(6)
        var autosaved = try Data(contentsOf: save)
        while ClassicBattery.gbaClock(in: autosaved)?[7] != 0x08 && timer.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            autosaved = try Data(contentsOf: save)
        }
        _ = try verifySave(autosaved, flash: controlFlash, control: 0x08, calendar: fullTime)
        try runtime.close()
        _ = try verifySave(Data(contentsOf: save), flash: controlFlash, control: 0x08, calendar: fullTime)
        try runtime.open(game)
        _ = try await observe(runtime, control: 0x08, calendar: halfDayTime, phase: "control-only cold start")
        try runtime.close()
    }

    @MainActor
    private func verifyLegacyImports(in runtime: Runtime, game: Game, save: URL, folder: URL) async throws {
        let flash = makeFlash()
        let opaque = flash + Data(repeating: 0xff, count: ClassicBattery.gbaClockSize)
        let legacySource = folder.appending(path: "Legacy input.sav")
        try opaque.write(to: legacySource)
        let local = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .weekday], from: .now)
        func bcd(_ value: Int) -> UInt8 { UInt8((value / 10) << 4 | value % 10) }
        let localDate = [bcd(try #require(local.year) % 100), bcd(try #require(local.month)),
                         bcd(try #require(local.day)), bcd(try #require(local.weekday) - 1)]

        try runtime.open(game)
        try runtime.importSave(from: legacySource)
        _ = try await observe(runtime, control: 0x40, calendar: localDate, phase: "invalid legacy RTC trailer")
        try runtime.close()
        #expect(try Data(contentsOf: save) == opaque)

        let rawSource = folder.appending(path: "Raw input.sav")
        try flash.write(to: rawSource)
        try runtime.open(game)
        try runtime.importSave(from: rawSource)
        _ = try await observe(runtime, control: 0x40, calendar: localDate, phase: "raw save without a clock")
        let backup = save.deletingLastPathComponent().appending(path: "Before import.sav")
        #expect(try Data(contentsOf: backup) == opaque)
        try runtime.close()
        let rawSave = try Data(contentsOf: save)
        #expect(Data(rawSave.prefix(ClassicBattery.gbaLinkSize)) == flash)
        let clock = try #require(ClassicBattery.gbaClock(in: rawSave))
        #expect(Array(clock.prefix(localDate.count)) == localDate)
        #expect(clock[7] == 0x40)
    }

    private func makeFlash(mode: UInt8 = 0xff, firstBank: UInt8 = 0x2a, secondBank: UInt8 = 0x73) -> Data {
        var bytes = Data(repeating: 0xff, count: ClassicBattery.gbaLinkSize)
        bytes[0x123] = firstBank
        bytes[0x124] = mode
        bytes[0x10123] = secondBank
        return bytes
    }

    private func verifySave(_ save: Data, flash: Data, control: UInt8, calendar: [UInt8]) throws -> Data {
        let clock = try #require(ClassicBattery.gbaClock(in: save), "Expected the desktop mGBA clock trailer")
        #expect(Data(save.prefix(ClassicBattery.gbaLinkSize)) == flash)
        #expect(Array(clock.prefix(6)) == calendar)
        #expect(clock[7] == control)
        #expect(clock.dropFirst(8).contains { $0 != 0 })
        return clock
    }

    @MainActor
    private func observe(_ runtime: Runtime, control: UInt8, calendar: [UInt8], phase: String,
                         linkProbe: Bool = false, secondPlayer: Bool = false) async throws -> [UInt8] {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        var observed: [UInt8] = []
        repeat {
            if let image = runtime.video.frame?.full, let data = image.dataProvider?.data,
               let pixels = CFDataGetBytePtr(data) {
                let seatOffset = secondPlayer ? 240 * 4 : 0
                let offset = seatOffset + (linkProbe ? 16 * image.bytesPerRow + 16 * 4 : 0)
                guard CFDataGetLength(data) >= offset + 36, pixels[offset + 1] > 200, pixels[offset] < 40 else {
                    try await Task.sleep(for: .milliseconds(25))
                    continue
                }
                // The original guest writes the low and high nibbles to the red and green components.
                observed = stride(from: offset + 4, to: offset + 36, by: 4).map { byte in
                    (pixels[byte] >> 3) | ((pixels[byte + 1] >> 3) << 4)
                }
                if observed[0] == control && observed.dropFirst().starts(with: calendar) { return observed }
            }
            try await Task.sleep(for: .milliseconds(25))
        } while clock.now < deadline
        let bytes = observed.map { String(format: "%02x", $0) }.joined(separator: " ")
        throw StudioError("\(phase) did not report the expected RTC calendar. Last guest bytes: \(bytes)")
    }
}

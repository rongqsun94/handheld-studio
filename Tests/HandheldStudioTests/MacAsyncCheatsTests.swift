import Foundation
import Testing
@testable import HandheldStudio
@testable import StudioCoreSupport

extension RuntimeTests {
    @Test @MainActor
    func macAsyncCheatEditorYieldsAndRejectsRetiredSession() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-cheat-editor-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let rom = try macCheatGuest(in: folder)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The cheat guest did not pause before editing") {
            runtime.paused && !runtime.hasContinuousFrameInFlight
        }
        try #require(runtime.supportsCheats)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let draft = GameCheat(name: "  Guest RAM  ", code: " 01A500C1\n", enabled: true)
        let entry = GameCheat(id: draft.id, name: "Guest RAM", code: "01A500C1", enabled: true)

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let runLoop = MainRunLoopProbe()
        defer { runLoop.stop() }
        let save = Task { @MainActor in
            try await runtime.saveCheats([draft], sessionID: sessionID)
        }
        do {
            try await waitForMacCoreTestCondition("The cheat edit blocked MainActor while the core worker was busy") {
                gate.isHoldingWorker && runtime.isGameTransitionInProgress && runLoop.ticks >= 4
            }
            #expect(runtime.cheats.isEmpty)
            #expect(runtime.snapshotSessionIdentity == sessionID)
            #expect(!files.fileExists(atPath: paths.gameDirectory(game).appending(path: "Cheats").path))
        } catch {
            gate.release()
            _ = await save.result
            throw error
        }
        gate.release()
        try await save.value

        #expect(!runtime.isGameTransitionInProgress)
        #expect(runtime.paused)
        #expect(runtime.cheats == [entry])
        let list = try macCheatList(for: game, paths: paths)
        let committed = try Data(contentsOf: list)
        #expect(try JSONDecoder().decode([GameCheat].self, from: committed) == [entry])

        try await runtime.closeInBackground()
        try await runtime.openInBackground(game)
        #expect(runtime.snapshotSessionIdentity != sessionID)
        #expect(runtime.cheats == [entry])
        await #expect(throws: CancellationError.self) {
            try await runtime.saveCheats([], sessionID: sessionID)
        }
        #expect(runtime.cheats == [entry])
        #expect(try Data(contentsOf: list) == committed)
    }

    @Test @MainActor
    func macAsyncCheatEditorRollsBackNativeListWhenAtomicWriteFails() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-cheat-rollback-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let rom = try macCheatGuest(in: folder)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        runtime.togglePause()
        try await waitForMacCoreTestCondition("The cheat guest did not pause before checking rollback") {
            runtime.paused && !runtime.hasContinuousFrameInFlight
        }
        try #require(runtime.supportsCheats)
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let original = GameCheat(name: "Original RAM value", code: "01A500C1", enabled: true)
        let replacement = GameCheat(name: "Replacement RAM value", code: "016D00C1", enabled: true)

        #expect(try await macCheatGuestValue(runtime, in: folder) == 0)
        try await runtime.saveCheats([original], sessionID: sessionID)
        #expect(try await macCheatGuestValue(runtime, in: folder) == 0xA5)
        try await runtime.reset()
        #expect(runtime.paused && runtime.snapshotSessionIdentity == sessionID)
        #expect(try await macCheatGuestValue(runtime, in: folder) == 0xA5)
        let destination = try macCheatList(for: game, paths: paths)
        let previous = try Data(contentsOf: destination)
        let backup = folder.appending(path: "Original Cheats.json")
        try files.moveItem(at: destination, to: backup)
        // Keep the parent writable. A nonempty directory at the final URL fails the
        // atomic replacement after mGBA has accepted the new code.
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        let collision = destination.appending(path: "Occupied")
        let sentinel = Data([0x41])
        try sentinel.write(to: collision)

        do {
            try await runtime.saveCheats([replacement], sessionID: sessionID)
            Issue.record("The cheat list replaced a nonempty directory.")
        } catch {
            #expect((error as NSError).domain == NSCocoaErrorDomain)
        }
        #expect(runtime.cheats == [original])
        #expect(!runtime.isGameTransitionInProgress)
        #expect(runtime.paused)
        #expect(try Data(contentsOf: backup) == previous)
        #expect(try Data(contentsOf: collision) == sentinel)
        #expect(try await macCheatGuestValue(runtime, in: folder) == 0xA5)

        try files.removeItem(at: destination)
        try files.moveItem(at: backup, to: destination)
        try await runtime.saveCheats([replacement], sessionID: sessionID)
        #expect(try await macCheatGuestValue(runtime, in: folder) == 0x6D)
        #expect(runtime.cheats == [replacement])
    }

    @Test @MainActor
    func softwareCheatSessionRollsBackNativeListWhenAtomicWriteFails() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-software-cheat-rollback-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let core = try StudioPaths(data: folder).core("mgba_cheats_libretro.dylib")
        let rom = try macCheatGuest(in: folder)
        try EmulationThread.shared.sync {
            Result { try Self.verifySoftwareCheatRollback(core: core, rom: rom, folder: folder) }
        }.get()
    }

    private static func verifySoftwareCheatRollback(core: URL, rom: URL, folder: URL) throws {
        let files = FileManager.default
        let session = try SoftwareEmulationSession(.init(id: UUID(), platform: .gb, core: core, rom: rom,
            saveFolder: folder, contentID: "cheat-guest", coreBuildID: "software-cheat-test"))
        defer { session.close() }
        try #require(session.supportsCheats)

        func guestValue() throws -> UInt8 {
            // The same guest used in the Mac test clears RAM on A and mirrors it to SRAM.
            for _ in 0..<8 { try session.run(input: .init(buttons: RetroButton.a.mask)) }
            for _ in 0..<8 { try session.run(input: .init()) }
            #expect(session.checkpointBattery() == nil)
            return try #require(Data(contentsOf: folder.appending(path: "Game.sav")).first)
        }

        #expect(try guestValue() == 0)
        try session.addCheat(title: "Original RAM value", code: "01A500C1")
        #expect(try guestValue() == 0xA5)
        let original = try #require(session.cheats.first)
        let file = folder.appending(path: "Cheats.json")
        let saved = try Data(contentsOf: file)
        let backup = folder.appending(path: "Original Cheats.json")
        try files.moveItem(at: file, to: backup)
        try files.createDirectory(at: file, withIntermediateDirectories: false)
        let collision = file.appending(path: "Occupied")
        try Data([0x41]).write(to: collision)

        do {
            try session.setCheat(id: original.id, enabled: false)
            Issue.record("The cheat list replaced a nonempty directory.")
        } catch {
            #expect((error as NSError).domain == NSCocoaErrorDomain)
        }
        #expect(session.cheats.map(\.id) == [original.id])
        #expect(session.cheats.map(\.enabled) == [true])
        #expect(try Data(contentsOf: backup) == saved)
        #expect(try Data(contentsOf: collision) == Data([0x41]))
        #expect(try guestValue() == 0xA5)

        try files.removeItem(at: file)
        try files.moveItem(at: backup, to: file)
        try session.setCheat(id: original.id, enabled: false)
        #expect(session.cheats.map(\.enabled) == [false])
        #expect(try guestValue() == 0)
    }
}

private func macCheatGuest(in folder: URL) throws -> URL {
    let generator = Process()
    generator.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    generator.arguments = [
        "-c", """
        import runpy
        import sys
        from pathlib import Path
        runpy.run_path("Tests/cheat-behavior.py")["make_gb"](Path(sys.argv[1]), False)
        """, folder.path,
    ]
    try generator.run()
    generator.waitUntilExit()
    try #require(generator.terminationStatus == 0)
    return folder.appending(path: "cheat-probe.gb")
}

private func macCheatList(for game: Game, paths: StudioPaths) throws -> URL {
    let storage = paths.gameDirectory(game).appending(path: "Cheats")
    let lists = try FileManager.default.contentsOfDirectory(at: storage, includingPropertiesForKeys: nil)
    try #require(lists.count == 1)
    return try #require(lists.first)
}

@MainActor
private func macCheatGuestValue(_ runtime: Runtime, in folder: URL) async throws -> UInt8 {
    // Pressing A clears the test cartridge's RAM before its loop mirrors RAM to SRAM.
    // An active GameShark code must write the value again after A is released.
    let clear = InputReplay.Frame(buttons: RetroButton.a.mask, touchX: 0, touchY: 0, touchDown: false)
    let released = InputReplay.Frame(buttons: 0, touchX: 0, touchY: 0, touchDown: false)
    for _ in 0..<8 { runtime.advanceOneFrame(input: clear) }
    for _ in 0..<8 { runtime.advanceOneFrame(input: released) }
    let export = folder.appending(path: "Guest \(UUID()).sav")
    try await runtime.exportSave(to: export)
    let data = try Data(contentsOf: export)
    return try #require(data.first)
}

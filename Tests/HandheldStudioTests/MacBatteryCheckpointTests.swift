import Foundation
import RetroBridge
import StudioCoreSupport
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test(.enabled(if: (try? StudioPaths().core("mgba_splitscreen_libretro.dylib")) != nil))
    @MainActor
    func macBatteryCheckpointKeepsPartialLinkWriteAndNewerForegroundSave() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-battery-\(UUID())")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let core = try StudioPaths(data: folder).core("mgba_splitscreen_libretro.dylib")
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/varooom-3d.gba")
        let session = try MacCoreSession.open { error in
            rb_create_with_gba_link(core.path, rom.path, rom.path, folder.path, folder.path, &error, error.count)
        }
        defer { session.close() }

        let legacyLength = 32 * 1024
        let erased = Data(repeating: 0xff, count: ClassicBattery.gbaLinkSize)
        let legacy = Data(erased.prefix(legacyLength))
        let checkpointBytes = battery(erased, replacingAt: 6, with: 0x31)
        let importedBytes = battery(erased, replacingAt: 6, with: 0x72)
        let secondBytes = battery(erased, replacingAt: erased.count - 2, with: 0x54)
        let secondClock = Data(repeating: 0x6b, count: ClassicBattery.gbaClockSize)
        let firstURL = folder.appending(path: "Player 1.sav")
        let secondFolder = folder.appending(path: "temporarily missing")
        let secondURL = secondFolder.appending(path: "Player 2.sav")
        try legacy.write(to: firstURL)
        let targets: [(id: UInt32, url: URL)] = [(0, firstURL), (3, secondURL)]
        let started = DispatchTime(uptimeNanoseconds: 60_000_000_000)
        var saves = MacBatterySession()
        saves.start(targets: targets, previous: [0: legacy, 3: erased], isGameBoyAdvance: true, at: started)
        saves.rememberGBAClock(secondClock, id: 3, loaded: false)

        try #require(session.access { CoreSessionData.writeMemory(checkpointBytes, id: 0, to: $0) })
        try #require(session.access { CoreSessionData.writeMemory(secondBytes, id: 3, to: $0) })
        saves.scheduleIfDue(in: session, at: started + .milliseconds(3_999), performance: nil)
        let earlyFailure = saves.receive(waitingFor: session)
        #expect(earlyFailure == nil)
        #expect(try Data(contentsOf: firstURL) == legacy)
        saves.scheduleIfDue(in: session, at: started + .seconds(4), performance: nil)

        // This foreground command must follow the queued disk write and its outcome.
        try #require(session.access { CoreSessionData.writeMemory(importedBytes, id: 0, to: $0) })
        let checkpointFailure = saves.receive(waitingFor: session)
        let failure = try #require(checkpointFailure)
        #expect(failure.destination == secondURL)
        #expect((failure.cause as NSError).domain == NSCocoaErrorDomain)
        #expect(failure.localizedDescription == failure.cause.localizedDescription)
        let message = RuntimeAlerts.message(for: failure as any Error)
        #expect(message.contains("Player 2.sav"))
        #expect(message.hasSuffix(failure.cause.localizedDescription))
        #expect(saves.lastWritten[0] == Data(checkpointBytes.prefix(legacyLength)))
        #expect(saves.lastWritten[3] == erased)
        #expect(try Data(contentsOf: firstURL) == saves.lastWritten[0])
        #expect(!files.fileExists(atPath: secondURL.path))

        try files.createDirectory(at: secondFolder, withIntermediateDirectories: false)
        try saves.flush(in: session, performance: nil)
        session.close()
        #expect(try Data(contentsOf: firstURL) == Data(importedBytes.prefix(legacyLength)))
        #expect(try Data(contentsOf: secondURL) == secondBytes + secondClock)
    }

    private func battery(_ bytes: Data, replacingAt index: Int, with value: UInt8) -> Data {
        var edited = bytes
        edited[index] = value
        return edited
    }
}

import CryptoKit
import Foundation
import ROMCatalog
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: ".build/fixtures/ereader/GBA-eReader-Scanner.gba"))) @MainActor
    func unifiedMGBALaunchesEReaderAndKeepsOrdinarySnapshots() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "handheld-mgba-reader-\(UUID())")
        defer { try? files.removeItem(at: directory) }
        let fixtures = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures")
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let scanner = try #require(try library.insert([fixtures.appending(path: "ereader/GBA-eReader-Scanner.gba")]))
        let game = try #require(try library.insert([fixtures.appending(path: "varooom-3d.gba")]))
        let card = try EReaderCard(file: fixtures.appending(path: "ereader/Original-Dotcode-A.raw"))
        let merged = try paths.core("mgba_cheats_libretro.dylib")
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        let launch = MacGameLaunch(game: scanner, paths: paths, link: nil, printer: false,
                                   dsLink: nil, pocketWalker: nil, retainedGBSaveLock: nil)
        #expect(try launch.preflight().readerCore == merged)
        try await runtime.openInBackground(scanner)
        try #require(runtime.eReaderPlayers == [0])
        #expect(!runtime.supportsSnapshots)
        #expect(!runtime.supportsInputReplay)
        runtime.togglePause()
        let readerSession = try #require(runtime.snapshotSessionIdentity)

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        #expect(runtime.eReaderPlayers == [0])
        #expect(runtime.pendingEReaderCards(player: 0) == 0)
        #expect(runtime.pendingEReaderCards(player: 1) == -1)
        #expect(gate.isHoldingWorker)

        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        var submitting = false
        var finished = false
        let queue = Task { @MainActor in
            submitting = true
            defer { finished = true }
            try await runtime.queueEReaderCards([card], player: 0, sessionID: readerSession)
        }
        try await waitForMacCoreTestCondition("Queuing e-Reader cards stalled MainActor while the worker was blocked") {
            submitting && !finished && probe.ticks >= 4 && gate.isHoldingWorker
        }
        #expect(runtime.pendingEReaderCards(player: 0) == 0)
        gate.release()
        try await queue.value
        #expect(runtime.pendingEReaderCards(player: 0) == 1)
        #expect(runtime.pendingEReaderCards(player: 1) == -1)

        await #expect(throws: CancellationError.self) {
            try await runtime.queueEReaderCards([card], player: 0, sessionID: UUID())
        }
        await #expect(throws: StudioError.self) {
            try await runtime.queueEReaderCards(Array(repeating: card, count: EReaderCard.capacity), player: 0,
                                               sessionID: readerSession)
        }
        #expect(runtime.pendingEReaderCards(player: 0) == 1)

        try await runtime.openInBackground(game)
        #expect(runtime.eReaderPlayers.isEmpty)
        #expect(runtime.supportsSnapshots)
        #expect(runtime.supportsInputReplay)
        runtime.togglePause()
        try await runtime.saveSnapshot(1)
        let state = paths.gameDirectory(game).appending(path: "Slot 1.state")
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: state))
        #expect(snapshot.coreID == SHA256.hash(data: try Data(contentsOf: merged, options: .mappedIfSafe)).description)
        if ROMPlatform.coreArchitecture == "arm64" { #expect(snapshot.coreStateFormat == .mgba) }
    }
}

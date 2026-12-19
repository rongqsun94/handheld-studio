import Combine
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import RetroBridge
import StudioCoreSupport
import Testing
@testable import HandheldStudio

private let walkerDiagnostic = URL(fileURLWithPath: ".build/ds-walker-guest/DS-Walker-Link.nds")
private let walkerFirmware = walkerDiagnostic.deletingLastPathComponent().appending(path: "accessory/Accessory-Diagnostic.bin")
private let walkerEEPROM = walkerDiagnostic.deletingLastPathComponent().appending(path: "accessory/Accessory-EEPROM.bin")

extension RuntimeTests {
    @Test @MainActor
    func macRuntimeRunsNativeCoresWhileMainActorIsBlocked() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-frames-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        let fixtures: [(String, CGSize)] = [
            ("dmg-acid2.gb", CGSize(width: 160, height: 144)),
            ("conways-conquerors.gbc", CGSize(width: 160, height: 144)),
            ("varooom-3d.gba", CGSize(width: 240, height: 160)),
            ("quina.nds", CGSize(width: 256, height: 384)),
            ("2048-3ds.3dsx", CGSize(width: 400, height: 480)),
        ]
        var sizes: [CGSize] = []
        let delivery = runtime.video.$frame.compactMap { $0 }.sink { frame in
            sizes.append(CGSize(width: frame.width, height: frame.height))
        }
        defer { delivery.cancel() }

        for (file, size) in fixtures {
            let game = try #require(try library.insert([threadingFixture(file)]))
            sizes.removeAll()
            try await runtime.openInBackground(game)
            try await waitForMacPlayback("\(file) did not start playing") {
                runtime.video.frame != nil && runtime.completedCoreFrames >= 3
            }

            // Observe the worker before main gets a chance to process the next frame delivery.
            let beforeBlockedMain = runtime.completedCoreFrames
            usleep(280_000)
            let afterBlockedMain = runtime.completedCoreFrames
            #expect(afterBlockedMain >= beforeBlockedMain + 2, "\(file) did not advance while main was blocked")

            let pausedImage = try #require(runtime.video.frame?.full)
            runtime.togglePause()
            #expect(runtime.video.frame?.full === pausedImage, "\(file) replaced the visible frame during pause")
            try await waitForMacPlayback("\(file) still had a frame in flight after pausing") {
                !runtime.hasContinuousFrameInFlight
            }
            let pausedAt = runtime.completedCoreFrames
            try await Task.sleep(for: .milliseconds(130))
            #expect(runtime.paused)
            #expect(runtime.completedCoreFrames == pausedAt, "\(file) advanced after pausing")
            #expect(runtime.video.frame?.full === pausedImage, "A previously queued frame replaced the paused image")

            runtime.togglePause()
            try await waitForMacPlayback("\(file) did not resume") {
                runtime.completedCoreFrames > pausedAt
            }
            #expect(!sizes.isEmpty)
            #expect(sizes.allSatisfy { $0 == size }, "\(file) presented a frame from a different console")

            // Leave pending delivery possible at shutdown, then open the next core without a yield.
            usleep(55_000)
            try await runtime.closeInBackground()
            #expect(runtime.video.frame == nil)
        }
        try await Task.sleep(for: .milliseconds(130))
        #expect(runtime.video.frame == nil, "The final closed session delivered a frame")
    }

    @Test @MainActor
    func macRuntimeKeepsLinkedGBAResponsiveAndDeliversSecondPlayerInput() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-mac-linked-frames-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let firstROM = threadingFixture("varooom-3d.gba")
        let secondROM = folder.appending(path: "Second.gba")
        try files.copyItem(at: firstROM, to: secondROM)
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let first = try #require(try library.insert([firstROM]))
        let second = try #require(try library.insert([secondROM]))
        let router = MacInputRouter()
        let keyboard = MacInputRouter.KeyboardContext(secondPlayer: true, speedCommands: false, microphone: false)
        let secondPlayerA: UInt16 = 5
        let runtime = Runtime(paths: paths, inputRouter: router)
        runtime.muted = true
        defer {
            _ = router.handleKey(secondPlayerA, pressed: false, context: keyboard)
            runtime.terminate()
        }

        try await runtime.openInBackground(first, link: CableLinkRequest(opponent: second, firstSave: nil, secondSave: nil))
        // Varooom settles on an input-driven title screen after its boot animation.
        try await waitForMacPlayback("Both GBA players did not reach the title screen") {
            runtime.completedCoreFrames >= 100 && runtime.video.frame?.top?.width == 240 &&
                runtime.video.frame?.touch?.width == 240
        }
        runtime.setSpeed(4)
        #expect(runtime.speed == 1)

        let frozenFrames: UInt64
        let titleScreens: (first: Data, second: Data)
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("Linked playback blocked the main run loop") {
                gate.isHoldingWorker && probe.ticks >= 4
            }
            frozenFrames = runtime.completedCoreFrames
            let frozenPicture = try #require(runtime.video.frame?.full)
            titleScreens = try #require(linkedGBACanvasPixels(runtime.video.frame))
            let ticksBeforeInput = probe.ticks
            try #require(router.handleKey(secondPlayerA, pressed: true, context: keyboard) == .controlsChanged)
            try await waitForMacCoreTestCondition("Player 2 input waited for the linked core") {
                gate.isHoldingWorker && probe.ticks >= ticksBeforeInput + 4
            }
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(runtime.video.frame?.full === frozenPicture)
            #expect(!runtime.hasContinuousFrameInFlight)
        }

        try await waitForMacPlayback("The linked worker did not resume and advance player 2 past the title screen") {
            guard runtime.completedCoreFrames >= frozenFrames + 3,
                  let screens = linkedGBACanvasPixels(runtime.video.frame) else { return false }
            return screens.second != titleScreens.second
        }
        let screens = try #require(linkedGBACanvasPixels(runtime.video.frame))
        #expect(screens.first == titleScreens.first, "Player 2 input also reached player 1")
        #expect(runtime.video.frame?.top?.width == 240 && runtime.video.frame?.touch?.width == 240)
    }

    @Test(.enabled(if: DSAccessoryCores(paths: StudioPaths())[.link] != nil), arguments: [1, 2]) @MainActor
    func macRuntimeKeepsDSLinkSeatResponsive(role: Int) async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-mac-ds-seat-\(UUID())")
        let saves = folder.appending(path: "Player \(role)", directoryHint: .isDirectory)
        let system = saves.appending(path: "System", directoryHint: .isDirectory)
        try files.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        var game = try #require(try library.insert([threadingFixture("quina.nds")]))
        game.preferredDSResolution = DSResolution.triple.rawValue
        let player = DSLinkPlayer(role: role, game: game, saves: saves, system: system, room: folder,
                                  owner: getpid(), downloadPlay: false)
        let access = try SaveProfileAccess(saves)
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer {
            runtime.terminate()
            withExtendedLifetime(access) {}
        }

        try await runtime.openInBackground(game, dsLink: player)
        #expect(runtime.dsLinkRole == role)
        #expect(runtime.currentSaveDirectory?.path == saves.path)
        try await verifyDSAccessoryPlayback(runtime)
    }

    @Test(.enabled(if: DSAccessoryCores(paths: StudioPaths())[.pocketWalker] != nil &&
                   (try? StudioPaths().core("pocketwalker-host")) != nil &&
                   [walkerDiagnostic, walkerFirmware, walkerEEPROM].allSatisfy {
                       FileManager.default.isReadableFile(atPath: $0.path)
                   })) @MainActor
    func macRuntimeKeepsPocketWalkerCartridgeResponsive() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-mac-pokewalker-\(UUID())")
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([walkerDiagnostic]))
        try #require(PocketWalkerSession.supports(game))

        let flash = paths.dsBatteryURL(game)
        let originalFlash = Data(repeating: 0xff, count: 512 * 1024)
        try files.createDirectory(at: paths.dsBatteryDirectory(game), withIntermediateDirectories: true)
        try originalFlash.write(to: flash)
        let images = PocketWalkerImages(directory: folder.appending(path: "Accessory", directoryHint: .isDirectory))
        try images.install(firmware: walkerFirmware, eeprom: walkerEEPROM)
        let access = try SaveProfileAccess(images.directory)
        defer { withExtendedLifetime(access) {} }

        let connection = try PocketWalkerConnection.make()
        defer { try? files.removeItem(at: connection.directory) }
        // SwiftPM has no app bundle to resolve the helper. Run its real H8 and IR host from Cores.
        let input = Pipe()
        let host = Process()
        host.executableURL = try paths.core("pocketwalker-host")
        host.arguments = [images.firmware.path, images.eeprom.path, connection.accessory.path, connection.cartridge.path]
        host.standardInput = input
        host.standardOutput = FileHandle.nullDevice
        try host.run()
        defer {
            if host.isRunning {
                host.terminate()
                host.waitUntilExit()
            }
        }
        try await waitForMacPlayback("The H8 helper did not open its IR socket") {
            host.isRunning && connection.accessoryReady
        }

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(game, pocketWalker: connection)
        #expect(runtime.pocketWalkerAttached)
        #expect(connection.cartridgeReady)
        try await verifyDSAccessoryPlayback(runtime)

        // The original test programs commit these records only after exchanging the IR request and response.
        var expectedFlash = originalFlash
        expectedFlash.replaceSubrange(0x65840..<0x6584c, with: [
            0x50, 0x57, 0x49, 0x52, 0x52, 0xa8, 0xc0, 0xd5, 0x7e, 0x69, 0x18, 0x0b,
        ])
        let originalEEPROM = try Data(contentsOf: walkerEEPROM)
        var expectedEEPROM = originalEEPROM
        expectedEEPROM.replaceSubrange(0x4220..<0x4226, with: "H8PASS".utf8)
        try await waitForMacPlayback("The DS and H8 diagnostics did not persist their IR exchange") {
            (try? Data(contentsOf: flash)) == expectedFlash && (try? Data(contentsOf: images.eeprom)) == expectedEEPROM
        }
        try await runtime.closeInBackground()
        try input.fileHandleForWriting.close()
        try await waitForMacPlayback("The H8 helper did not exit after its control pipe closed") { !host.isRunning }
        #expect(host.terminationStatus == 0)
        #expect(!connection.cartridgeReady)
        #expect(!connection.accessoryReady)
        #expect(try Data(contentsOf: flash) == expectedFlash)
        #expect(try Data(contentsOf: images.eeprom) == expectedEEPROM)
        #expect(try Data(contentsOf: walkerEEPROM) == originalEEPROM)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: ".build/fixtures/Printer-Card.gb"))) @MainActor
    func macRuntimeKeepsGameBoyPrinterResponsiveAndPublishesPaper() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-printer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture("Printer-Card.gb")]))
        let router = MacInputRouter()
        let keyboard = MacInputRouter.KeyboardContext(secondPlayer: false, speedCommands: true, microphone: false)
        let primaryA: UInt16 = 7
        let runtime = Runtime(paths: paths, inputRouter: router)
        runtime.muted = true
        defer {
            _ = router.handleKey(primaryA, pressed: false, context: keyboard)
            runtime.terminate()
        }

        try await runtime.openInBackground(game, printer: true)
        try #require(runtime.gameBoyPrinterConnected)
        runtime.setSpeed(4)
        try await waitForMacPlayback("The printer guest did not boot") {
            runtime.completedCoreFrames >= 20 && runtime.video.frame?.width == 160
        }

        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("Printing blocked the main run loop") {
                gate.isHoldingWorker && probe.ticks >= 4
            }
            let frozenFrames = runtime.completedCoreFrames
            let ticksBeforeInput = probe.ticks
            try #require(router.handleKey(primaryA, pressed: true, context: keyboard) == .controlsChanged)
            try await waitForMacCoreTestCondition("Printer input waited for the core thread") {
                gate.isHoldingWorker && probe.ticks >= ticksBeforeInput + 4
            }
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(runtime.gameBoyPrints.isEmpty)
            #expect(!runtime.hasContinuousFrameInFlight)
        }

        try await waitForMacPlayback("The printer guest did not send its page") {
            runtime.gameBoyPrints.count == 1
        }
        _ = router.handleKey(primaryA, pressed: false, context: keyboard)
        let page = try #require(runtime.gameBoyPrints.first)
        let width = 160
        let top = 16
        let imageRows = 80
        let bottom = 32
        try #require(page.image.width == width && page.image.height == top + imageRows + bottom)
        let pixels = try #require(page.image.dataProvider?.data) as Data
        try #require(pixels.count == width * (top + imageRows + bottom))
        let imageStart = width * top
        let imageEnd = width * (top + imageRows)
        #expect(pixels.prefix(imageStart).allSatisfy { $0 == 255 })
        #expect(Set(pixels[imageStart..<imageEnd]) == Set<UInt8>([0, 85, 170, 255]))
        #expect(pixels.suffix(width * bottom).allSatisfy { $0 == 255 })

        let sessionID = try #require(runtime.snapshotSessionIdentity)
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        let disconnect = Task { @MainActor in
            try await runtime.setGameBoyPrinterConnectedInBackground(false, sessionID: sessionID)
        }
        try await waitForMacCoreTestCondition("Disconnecting the printer waited on the main actor") {
            runtime.isGameTransitionInProgress && gate.isHoldingWorker && probe.ticks >= 4
        }
        #expect(runtime.gameBoyPrinterConnected)
        #expect(runtime.gameBoyPrints.map(\.id) == [page.id])
        gate.release()
        try await disconnect.value
        #expect(!runtime.gameBoyPrinterConnected)
        #expect(!runtime.isGameTransitionInProgress)
        #expect(runtime.gameBoyPrints.map(\.id) == [page.id])
        let retained = try #require(runtime.gameBoyPrints.first?.image.dataProvider?.data)
        #expect((retained as Data) == pixels)

        await #expect(throws: CancellationError.self) {
            try await runtime.setGameBoyPrinterConnectedInBackground(true, sessionID: UUID())
        }
        #expect(!runtime.gameBoyPrinterConnected)
        try await runtime.setGameBoyPrinterConnectedInBackground(true, sessionID: sessionID)
        #expect(runtime.gameBoyPrinterConnected)
        #expect(runtime.gameBoyPrints.map(\.id) == [page.id])
    }

    @Test(arguments: [false, true]) @MainActor
    func macRuntimePausesAndResumesWhileCoreIsBlocked(resumeWhileBlocked: Bool) async throws {
        try await verifyClockPauseWhileCoreIsBlocked(fixture: "varooom-3d.gba", resumeWhileBlocked: resumeWhileBlocked)
    }

    @Test(arguments: [2, 4]) @MainActor
    func macFrameClockRetiresInFlightAudioWhenEnteringFastForward(multiplier: Int) async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-mac-fast-audio-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let coreURL = try StudioPaths(data: folder).core("mgba_cheats_libretro.dylib")
        let rom = threadingFixture("varooom-3d.gba")
        let session = try MacCoreSession.open { error in
            rb_create(coreURL.path, rom.path, folder.path, folder.path, &error, error.count)
        }
        defer { session.close() }

        let audio = AudioOutput(collectsPerformance: true)
        let gate = MacCoreWorkerGate(holdsQueue: false)
        let clock = MacFrameClock(session: session, fps: session.metadata.framesPerSecond, audio: audio,
                                  performance: nil, beforeAudioEnqueue: { gate.hold() }, deliveryReady: { _ in })
        defer {
            gate.release()
            clock.stop()
        }
        let controls = MacInputRouter().snapshot(platform: .gba, secondPlayer: false, dsLinkRole: nil)
        func play(at speed: Int, clearingAudio: Bool = false) {
            clock.submit(.init(controls: controls, multiplier: speed, muted: false,
                               rewindInterval: nil, displayMode: .raster), clearingAudio: clearingAudio)
        }
        play(at: 1)
        try await gate.waitUntilHeld()
        let before = clock.completedFrames
        let enqueued = try #require(audio.performanceCounters?.enqueuedFrames)
        #expect(enqueued == 0)

        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        play(at: multiplier, clearingAudio: multiplier == 4)
        try await waitForMacCoreTestCondition("Changing speed stalled the run loop behind an audio batch") {
            gate.isHoldingWorker && probe.ticks >= 4
        }
        #expect(clock.completedFrames == before)
        gate.release()

        let expected = before + UInt64(multiplier) + 1
        try await waitForMacCoreTestCondition("Fast-forward failed to deliver guest frames") {
            clock.completedFrames >= expected
        }
        clock.stop()
        let delivery = clock.takeDelivery()
        #expect(delivery.frames >= Int(expected))
        #expect(delivery.image != nil)
        #expect(audio.performanceCounters?.enqueuedFrames == enqueued,
                "A late 1× sample reached the speakers during fast-forward")

        play(at: 1)
        try await waitForMacCoreTestCondition("Returning to 1× did not resume audio") {
            (audio.performanceCounters?.enqueuedFrames ?? 0) > enqueued
        }
    }

    @Test @MainActor
    func macFrameClockReleasesAnAcceptedFrameAfterItsCoreCloses() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-mac-closed-frame-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let core = try StudioPaths(data: folder).core("mgba_cheats_libretro.dylib")
        let rom = threadingFixture("varooom-3d.gba")
        let session = try MacCoreSession.open { error in
            rb_create(core.path, rom.path, folder.path, folder.path, &error, error.count)
        }
        defer { session.close() }

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let clock = MacFrameClock(session: session, fps: session.metadata.framesPerSecond, audio: AudioOutput(),
                                  performance: nil, deliveryReady: { _ in })
        let closing = session.enqueueClose()
        let controls = MacInputRouter().snapshot(platform: .gba, secondPlayer: false, dsLinkRole: nil)
        clock.submit(.init(controls: controls, multiplier: 1, muted: true, rewindInterval: nil, displayMode: .raster))
        try await waitForMacCoreTestCondition("The timer did not queue a frame behind the core close") {
            clock.hasFrameInFlight && gate.isHoldingWorker
        }

        gate.release()
        await closing.waitInBackground()
        try await waitForMacCoreTestCondition("The closed core left a frame marked as pending") {
            !clock.hasFrameInFlight
        }
        #expect(!clock.suspend())
        #expect(clock.completedFrames == 0)
        #expect(clock.takeDelivery().image == nil)
    }

    @Test @MainActor
    func macRuntimeStepsOnePausedFrameWithoutBlockingMainRunLoop() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-step-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacPlayback("The GBA did not publish a frame before pausing") {
            runtime.video.frame != nil && runtime.completedCoreFrames >= 3
        }
        runtime.togglePause()
        try await waitForMacPlayback("Pausing did not retire the continuous frame") {
            !runtime.hasContinuousFrameInFlight
        }
        let before = runtime.completedCoreFrames
        let previous = try #require(runtime.video.frame?.full)
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }

        try #require(runtime.requestFrameStep())
        #expect(!runtime.requestFrameStep(), "The second press queued a second frame before the first was acknowledged")
        try await waitForMacCoreTestCondition("Stepping blocked the main run loop behind the core") {
            gate.isHoldingWorker && runtime.frameStepInProgress && probe.ticks >= 4
        }
        #expect(runtime.paused && runtime.completedCoreFrames == before)
        #expect(runtime.video.frame?.full === previous)

        gate.release()
        try await waitForMacPlayback("The acknowledged frame did not arrive while paused") {
            !runtime.frameStepInProgress && runtime.video.frame?.full !== previous
        }
        let frame = try #require(runtime.video.frame)
        #expect(frame.width == 240 && frame.height == 160 && frame.softwareRaster == nil)
        #expect(runtime.paused && runtime.canAdvanceOneFrame)
        try await Task.sleep(for: .milliseconds(80))
        #expect(runtime.completedCoreFrames == before + 1)
        #expect(runtime.video.frame?.full === frame.full)
    }

    @Test(.enabled(if: StudioPaths().enhancedCore(for: .threeDS) != nil)) @MainActor
    func macRuntimePauseRecenters3DSMotionWhileCoreIsBlocked() async throws {
        try await verifyClockPauseWhileCoreIsBlocked(fixture: "2048-3ds.3dsx", resumeWhileBlocked: true)
    }

    @MainActor
    private func verifyClockPauseWhileCoreIsBlocked(fixture: String, resumeWhileBlocked: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-pause-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture(fixture)]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacPlayback("\(fixture) did not start playing") {
            runtime.video.frame != nil && runtime.completedCoreFrames >= 3
        }
        if game.platform == .threeDS {
            try #require(runtime.supportsThreeDSMotion)
            let aim = CGPoint(x: 0.65, y: -0.4)
            runtime.setThreeDSAim(aim)
            try #require(runtime.threeDSAim == aim)
        }

        let frozenFrames: UInt64
        let frozenPicture: CGImage
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("The clock did not submit a \(fixture) frame behind the gate") {
                gate.isHoldingWorker && runtime.hasContinuousFrameInFlight
            }
            frozenFrames = runtime.completedCoreFrames
            frozenPicture = try #require(runtime.video.frame?.full)

            runtime.togglePause()
            try #require(gate.isHoldingWorker && runtime.paused, "Pause waited for the core")
            if game.platform == .threeDS { #expect(runtime.threeDSAim == .zero) }
            let pausedTicks = probe.ticks
            try await waitForMacCoreTestCondition("The main run loop stopped while the paused core was blocked") {
                gate.isHoldingWorker && probe.ticks >= pausedTicks + 4
            }
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(runtime.video.frame?.full === frozenPicture)

            if resumeWhileBlocked {
                runtime.togglePause()
                try #require(gate.isHoldingWorker && !runtime.paused, "Resume waited for the core")
                let resumedTicks = probe.ticks
                try await waitForMacCoreTestCondition("The main run loop stopped while the resumed core was blocked") {
                    gate.isHoldingWorker && probe.ticks >= resumedTicks + 4
                }
                #expect(runtime.completedCoreFrames == frozenFrames)
                #expect(runtime.video.frame?.full === frozenPicture)
            }
        }

        if !resumeWhileBlocked {
            try await waitForMacCoreTestCondition("The paused clock did not retire its queued \(fixture) frame") {
                !runtime.hasContinuousFrameInFlight
            }
            try await Task.sleep(for: .milliseconds(130))
            #expect(runtime.paused)
            #expect(runtime.completedCoreFrames == frozenFrames, "The paused core ran its retired frame")
            #expect(runtime.video.frame?.full === frozenPicture)
            runtime.togglePause()
        }

        try await waitForMacCoreTestCondition("\(fixture) did not present new frames after resuming") {
            runtime.completedCoreFrames >= frozenFrames + 3 && runtime.video.frame?.full !== frozenPicture
        }
    }

    @Test(.enabled(if: (try? StudioPaths().dsCore(resolution: .double)) != nil)) @MainActor
    func macRuntimePacesOpenGLDSWithoutMainActor() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-opengl-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture("quina.nds")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try library.setDSResolution(.triple, for: game)
        try await runtime.openInBackground(#require(library.selection))
        try await waitForMacPlayback("DS OpenGL did not produce a 3× frame") {
            (runtime.video.metalFrame?.width ?? runtime.video.frame?.width) == 768 &&
                (runtime.video.metalFrame?.height ?? runtime.video.frame?.height) == 1152
        }
        #expect(runtime.dsResolution == .triple)
        #expect(coreFramesWhileMainIsBlocked(runtime) >= 2)
    }

    @Test @MainActor
    func macRuntimePreservesGBAFastForwardRewindAndPauseSnapshots() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-state-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacPlayback("GBA did not accumulate rewind history") {
            runtime.video.frame != nil && runtime.historyAvailable
        }

        let normal = coreFramesWhileMainIsBlocked(runtime)
        #expect(normal > 0)
        runtime.setSpeed(4)
        let accelerated = coreFramesWhileMainIsBlocked(runtime)
        #expect(accelerated > normal)
        runtime.setSpeed(1)

        runtime.togglePause()
        try await waitForMacPlayback("GBA still had a frame in flight after pausing") {
            !runtime.hasContinuousFrameInFlight
        }
        let beforeRewind = runtime.completedCoreFrames
        try #require(runtime.requestRewindCheckpoint())
        try await waitForMacPlayback("The paused GBA did not restore its rewind checkpoint") {
            !runtime.rewindStepInProgress && runtime.completedCoreFrames == beforeRewind + 1
        }
        let rewindImage = try #require(runtime.video.frame?.full)
        let before = folder.appending(path: "rewound.png")
        let sessionID = try #require(runtime.snapshotSessionIdentity)
        try await runtime.screenshot(to: before, sessionID: sessionID)
        try await runtime.saveSnapshot(1)

        try await runtime.reset()
        #expect(!runtime.historyAvailable)
        let resetAt = runtime.completedCoreFrames
        runtime.advanceOneFrame()
        #expect(runtime.completedCoreFrames == resetAt + 1)
        #expect(runtime.video.frame?.full !== rewindImage)

        try await runtime.loadSnapshot(1)
        let restoredImage = try #require(runtime.video.frame?.full)
        let restoredAt = runtime.completedCoreFrames
        try await Task.sleep(for: .milliseconds(130))
        #expect(runtime.video.frame?.full === restoredImage)
        #expect(runtime.completedCoreFrames == restoredAt)
        let after = folder.appending(path: "restored.png")
        try await runtime.screenshot(to: after, sessionID: sessionID)
        #expect(try screenshotPixels(before) == screenshotPixels(after))
    }

    @Test(arguments: [false, true]) @MainActor
    func macRuntimeKeepsRunLoopResponsiveDuringHeldRewind(releaseWhileBlocked: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-held-rewind-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture("varooom-3d.gba")]))
        let router = MacInputRouter()
        let keyboard = MacInputRouter.KeyboardContext(secondPlayer: false, speedCommands: true, microphone: false)
        let runtime = Runtime(paths: paths, inputRouter: router)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacPlayback("GBA did not advance beyond its first rewind checkpoint") {
            runtime.video.frame != nil && runtime.historyAvailable && runtime.completedCoreFrames >= 31
        }

        let slots = paths.gameDirectory(game)
        try await runtime.saveSnapshot(1)
        let beforeHostFrame = runtime.completedCoreFrames
        let beforeGuestFrame = try gbaGuestFrame(in: slots.appending(path: "Slot 1.state"))
        let frozenFrames: UInt64
        let frozenPicture: CGImage
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("The run loop did not tick with the GBA core held") {
                gate.isHoldingWorker && probe.ticks >= 4
            }
            frozenFrames = runtime.completedCoreFrames
            frozenPicture = try #require(runtime.video.frame?.full)
            try #require(router.handleKey(51, pressed: true, context: keyboard) == .controlsChanged)
            try await waitForMacCoreTestCondition("Starting rewind blocked the main run loop behind a GBA frame") {
                gate.isHoldingWorker && runtime.rewinding
            }
            let ticksBefore = probe.ticks
            try await waitForMacCoreTestCondition("Holding rewind stalled the main run loop",
                                                  timeout: .milliseconds(500)) {
                gate.isHoldingWorker && probe.ticks >= ticksBefore + 4
            }
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(runtime.video.frame?.full === frozenPicture)

            if releaseWhileBlocked {
                try #require(router.handleKey(51, pressed: false, context: keyboard) == .controlsChanged)
                try await waitForMacCoreTestCondition("Releasing rewind waited for the GBA core") {
                    gate.isHoldingWorker && !runtime.rewinding
                }
            }
        }

        if releaseWhileBlocked {
            try await waitForMacCoreTestCondition("GBA playback did not resume after releasing rewind") {
                runtime.completedCoreFrames >= frozenFrames + 3
            }
        } else {
            try await waitForMacCoreTestCondition("GBA did not publish its rewound picture", timeout: .seconds(5)) {
                runtime.rewinding && !runtime.historyAvailable && runtime.completedCoreFrames > frozenFrames &&
                    runtime.video.frame?.full !== frozenPicture
            }
        }
        runtime.togglePause()
        _ = router.handleKey(51, pressed: false, context: keyboard)
        try await runtime.saveSnapshot(2)
        let afterHostFrame = runtime.completedCoreFrames
        let afterGuestFrame = try gbaGuestFrame(in: slots.appending(path: "Slot 2.state"))
        if releaseWhileBlocked {
            #expect(afterGuestFrame == beforeGuestFrame + afterHostFrame - beforeHostFrame,
                    "A released key must not restore a checkpoint later")
        } else {
            #expect(afterGuestFrame < beforeGuestFrame, "Holding rewind must restore an earlier native GBA frame")
        }
    }

    @Test @MainActor
    func macRuntimeRewindsOnceFromPausedToolbarWithoutBlockingMainRunLoop() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-mac-toolbar-rewind-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([threadingFixture("varooom-3d.gba")]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        try await waitForMacPlayback("GBA did not advance beyond its first rewind checkpoint") {
            runtime.video.frame != nil && runtime.historyAvailable && runtime.completedCoreFrames >= 31
        }

        runtime.togglePause()
        let slots = paths.gameDirectory(game)
        try await runtime.saveSnapshot(1)
        let beforeGuestFrame = try gbaGuestFrame(in: slots.appending(path: "Slot 1.state"))
        let pausedHostFrame = runtime.completedCoreFrames
        let pausedImage = try #require(runtime.video.frame?.full)
        var redraws = 0
        let delivery = runtime.video.$frame.dropFirst().compactMap { $0 }.sink { _ in redraws += 1 }
        defer { delivery.cancel() }

        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            runtime.requestRewindCheckpoint()
            try await waitForMacCoreTestCondition("The paused rewind blocked the main run loop", timeout: .milliseconds(500)) {
                gate.isHoldingWorker && runtime.rewindStepInProgress && probe.ticks >= 4
            }
            #expect(runtime.paused)
            #expect(runtime.completedCoreFrames == pausedHostFrame)
            #expect(runtime.video.frame?.full === pausedImage)
            #expect(redraws == 0)
        }

        try await waitForMacCoreTestCondition("The paused rewind did not redraw its restored GBA frame") {
            !runtime.rewindStepInProgress && redraws > 0
        }
        let rewoundImage = try #require(runtime.video.frame?.full)
        #expect(rewoundImage !== pausedImage)
        try await Task.sleep(for: .milliseconds(130))
        #expect(runtime.paused)
        #expect(runtime.completedCoreFrames == pausedHostFrame + 1)
        #expect(runtime.video.frame?.full === rewoundImage)
        #expect(redraws == 1)

        try await runtime.saveSnapshot(2)
        let afterGuestFrame = try gbaGuestFrame(in: slots.appending(path: "Slot 2.state"))
        #expect(afterGuestFrame < beforeGuestFrame)
    }

    private func threadingFixture(_ filename: String) -> URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/\(filename)")
    }

    @MainActor
    private func verifyDSAccessoryPlayback(_ runtime: Runtime) async throws {
        try await waitForMacPlayback("The DS accessory session did not present a native frame") {
            runtime.completedCoreFrames >= 3 && runtime.video.frame?.full != nil
        }
        #expect(runtime.dsResolution == .native)
        #expect(!runtime.canPause)
        #expect(!runtime.supportsSnapshots && !runtime.supportsInputReplay)
        runtime.setSpeed(4)
        #expect(runtime.speed == 1)

        try #require(runtime.supportsMicrophone)
        try await verifyDSWorkerGate(runtime, withMicrophone: false)
        try await verifyDSWorkerGate(runtime, withMicrophone: true)
        #expect(runtime.video.frame?.top?.width == 256 && runtime.video.frame?.touch?.width == 256)
        try await waitForMacPlayback("The microphone pulse did not release as frames resumed") {
            !runtime.microphoneActive
        }
    }

    @MainActor
    private func verifyDSWorkerGate(_ runtime: Runtime, withMicrophone: Bool) async throws {
        if withMicrophone { runtime.pulseMicrophone() }
        let frozenFrames: UInt64
        let frozenPicture: CGImage
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let probe = MainRunLoopProbe()
            defer { probe.stop() }
            try await waitForMacCoreTestCondition("DS playback stalled while preparing its next frame") {
                gate.isHoldingWorker && probe.ticks >= 4
            }
            if withMicrophone {
                try await waitForMacCoreTestCondition("DS playback did not queue its microphone frame") {
                    gate.isHoldingWorker && runtime.hasPendingPeripheralFrame
                }
            }
            frozenFrames = runtime.completedCoreFrames
            frozenPicture = try #require(runtime.video.frame?.full)
            let ticksBefore = probe.ticks
            try await waitForMacCoreTestCondition("The DS accessory blocked the run loop behind an accepted frame") {
                gate.isHoldingWorker && probe.ticks >= ticksBefore + 4
            }
            #expect(runtime.completedCoreFrames == frozenFrames)
            #expect(runtime.video.frame?.full === frozenPicture)
            #expect(!runtime.hasContinuousFrameInFlight, "DS accessory playback entered the continuous frame clock")
        }

        try await waitForMacPlayback("The DS accessory did not resume after the worker was released") {
            runtime.completedCoreFrames >= frozenFrames + 3 && runtime.video.frame?.full !== frozenPicture
        }
    }

    @MainActor
    private func linkedGBACanvasPixels(_ frame: VideoFrame?) -> (first: Data, second: Data)? {
        let canvasRowBytes = 240 * 4
        guard let image = frame?.full, image.width == 480, image.height == 160,
              image.bytesPerRow >= canvasRowBytes * 2, let pixels = frame?.pixels,
              pixels.count >= image.bytesPerRow * image.height else { return nil }
        var first = Data(capacity: canvasRowBytes * image.height)
        var second = Data(capacity: canvasRowBytes * image.height)
        for row in 0..<image.height {
            let start = row * image.bytesPerRow
            let middle = start + canvasRowBytes
            first.append(pixels[start..<middle])
            second.append(pixels[middle..<(middle + canvasRowBytes)])
        }
        return (first, second)
    }

    @MainActor
    private func coreFramesWhileMainIsBlocked(_ runtime: Runtime) -> UInt64 {
        let before = runtime.completedCoreFrames
        usleep(260_000)
        return runtime.completedCoreFrames - before
    }

    @MainActor
    private func waitForMacPlayback(_ message: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(ready(), Comment(rawValue: message))
    }

    private func screenshotPixels(_ file: URL) throws -> Data {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * context.height)
    }

    private func gbaGuestFrame(in file: URL) throws -> UInt64 {
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
        // mGBA's documented GBASerializedState video frame counter is at 0x1FC in the raw state.
        let frameOffset = 0x1FC
        try #require(snapshot.bytes.count >= frameOffset + MemoryLayout<UInt32>.size)
        return try snapshot.bytes.withUnsafeBytes { bytes in
            let magic = UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self))
            try #require(magic & 0xFF00_0000 == 0x0100_0000, "Expected a raw mGBA GBA save state")
            return UInt64(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: frameOffset, as: UInt32.self)))
        }
    }
}

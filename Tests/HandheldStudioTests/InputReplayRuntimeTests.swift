import CoreGraphics
import CryptoKit
import Foundation
import ROMCatalog
import StudioCoreSupport
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test(arguments: ReplayFixture.allCases) @MainActor
    fileprivate func inputReplayRecreatesHomebrewAfterReopening(_ fixture: ReplayFixture) async throws {
        try await verifyInputReplay(fixture, resolution: .native)
    }

    @Test(.enabled(if: (try? StudioPaths().dsCore(resolution: .double)) != nil)) @MainActor
    fileprivate func inputReplayRecreatesHighResolutionDSAfterReopening() async throws {
        try await verifyInputReplay(.ds, resolution: .triple)
    }

    @Test @MainActor
    fileprivate func dsFirmwareLanguageReplaysAfterReopeningAndRejectsOtherLanguages() async throws {
        try await verifyInputReplay(.ds, resolution: .native, language: .japanese)
    }

    @Test @MainActor
    func backgroundReplayCommandsKeepGBResponsiveAndPreservePauseAndDigest() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-gb-replay-commands-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let fixture = ReplayFixture.gb
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: ".build/fixtures/\(fixture.rawValue)")
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        fixture.prepare(runtime)
        runtime.setSpeed(2)
        let session = try #require(runtime.snapshotSessionIdentity)
        let pictureBeforeRecording = try #require(runtime.video.frame?.full)
        let replay = folder.appending(path: "GB.hhreplay")

        let canceled = try await replayCommandBehindCoreGate(runtime, mode: .idle, cancel: true) {
            try await runtime.startInputRecordingInBackground(to: replay)
        }
        try #require(throws: CancellationError.self) { try canceled.get() }
        #expect(runtime.inputReplayMode == .idle && runtime.paused && runtime.speed == 2)
        #expect(runtime.snapshotSessionIdentity == session && runtime.video.frame?.full === pictureBeforeRecording)
        #expect(!FileManager.default.fileExists(atPath: replay.path))

        try await replayCommandBehindCoreGate(runtime, mode: .idle) {
            try await runtime.startInputRecordingInBackground(to: replay)
        }.get()
        #expect(runtime.inputReplayMode == .recording && runtime.paused && runtime.speed == 1)
        fixture.interact(runtime)
        let recordedPicture = try ReplayPicture(runtime, inspectDSTiles: false)
        try await replayCommandBehindCoreGate(runtime, mode: .recording) {
            try await runtime.stopInputRecordingInBackground()
        }.get()
        #expect(runtime.inputReplayMode == .idle && runtime.paused && runtime.speed == 2)
        #expect(try InputReplay.read(from: replay).frameCount == fixture.replayFrames)

        advance(runtime, frames: 9, input: Joypad.right.input)
        let returnPicture = try ReplayPicture(runtime, inspectDSTiles: false)
        try await runtime.playInputReplayInBackground(from: replay)
        #expect(runtime.inputReplayMode == .playing && runtime.paused && runtime.speed == 1)
        advance(runtime, frames: fixture.replayFrames, input: Joypad.b.input)
        #expect(runtime.inputReplayMode == .finished)
        #expect(runtime.status?.contains("最后一帧一致") == true)
        #expect(try ReplayPicture(runtime, inspectDSTiles: false) == recordedPicture)

        try await replayCommandBehindCoreGate(runtime, mode: .finished) {
            try await runtime.stopInputReplayInBackground()
        }.get()
        #expect(runtime.inputReplayMode == .idle && runtime.paused && runtime.speed == 2)
        #expect(runtime.snapshotSessionIdentity == session)
        #expect(try ReplayPicture(runtime, inspectDSTiles: false) == returnPicture)
    }

    @Test @MainActor
    func rejectedNativeReplayRestoresOriginalProgress() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-replay-rollback-\(UUID())")
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let fixture = ReplayFixture.gb
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/\(fixture.rawValue)")
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        fixture.prepare(runtime)
        runtime.setSpeed(2)

        let recorded = folder.appending(path: "Recorded.hhreplay")
        try await runtime.startInputRecordingInBackground(to: recorded)
        fixture.interact(runtime)
        try await runtime.stopInputRecordingInBackground()
        let original = try InputReplay.read(from: recorded)
        var rejected = try InputReplay(coreID: original.coreID, romID: original.romID,
                                       initialState: Data([0]), initialMemory: original.initialMemory)
        rejected.append(Joypad.b.input)
        let source = folder.appending(path: "Rejected.hhreplay")
        try rejected.write(to: source)

        try await runtime.saveSnapshot(1)
        advance(runtime, frames: 16, input: Joypad.right.input)
        let expected = try ReplayPicture(runtime, inspectDSTiles: false)
        try await runtime.loadSnapshot(1)
        let before = try ReplayPicture(runtime, inspectDSTiles: false)
        let session = try #require(runtime.snapshotSessionIdentity)
        let frames = runtime.completedCoreFrames
        await #expect(throws: InputReplaySessionIssue.cannotStart) {
            try await runtime.playInputReplayInBackground(from: source)
        }

        #expect(runtime.snapshotSessionIdentity == session)
        #expect(runtime.inputReplayMode == .idle && runtime.paused && runtime.speed == 2)
        #expect(runtime.completedCoreFrames == frames)
        #expect(try ReplayPicture(runtime, inspectDSTiles: false) == before)
        advance(runtime, frames: 16, input: Joypad.right.input)
        #expect(try ReplayPicture(runtime, inspectDSTiles: false) == expected)
    }

    @Test @MainActor
    func backgroundDSReplayRestoresLiveMediaAfterUndoAndCopyFailure() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-ds-replay-commands-\(UUID())")
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let fixture = ReplayFixture.ds
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/\(fixture.rawValue)")
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }
        try await runtime.openInBackground(game)
        fixture.prepare(runtime)
        let replay = folder.appending(path: "DS.hhreplay")
        try await runtime.startInputRecordingInBackground(to: replay)
        fixture.interact(runtime)
        let recordedPicture = try ReplayPicture(runtime, inspectDSTiles: true)
        try await runtime.stopInputRecordingInBackground()
        let replayFiles = try DSReplayFiles(paths: paths, game: game)
        let original = try #require(runtime.snapshotSessionIdentity)

        try await runtime.playInputReplayInBackground(from: replay)
        let disposable = try replayFiles.modifyPlaybackCopy()
        let liveFiles = try DSReplayFiles(paths: paths, game: game)
        #expect(runtime.snapshotSessionIdentity != original && runtime.paused)
        advance(runtime, frames: fixture.replayFrames)
        #expect(runtime.status?.contains("最后一帧一致") == true)
        #expect(try ReplayPicture(runtime, inspectDSTiles: true) == recordedPicture)
        try liveFiles.expectLiveFilesUnchanged("Playback did not change the live firmware or virtual card")

        try await runtime.stopInputReplayInBackground()
        #expect(runtime.game?.id == game.id && runtime.inputReplayMode == .idle && runtime.paused)
        #expect(!files.fileExists(atPath: disposable.path))
        #expect(try ReplayPicture(runtime, inspectDSTiles: true) == recordedPicture)
        try liveFiles.expectLiveFilesUnchanged("Undo preserved the live profile", afterRemount: true)

        let restored = try #require(runtime.snapshotSessionIdentity)
        let working = try paths.dsSystemProfile.workingDirectory(language: game.dsFirmwareLanguage)
        let outside = folder.appending(path: "Original data.bin")
        let link = working.appending(path: "Fixture link.bin")
        let protected = Data([2, 7, 1, 8])
        try protected.write(to: outside)
        try files.createSymbolicLink(at: link, withDestinationURL: outside)
        await #expect(throws: InputReplaySessionIssue.dsSymlink) {
            try await runtime.playInputReplayInBackground(from: replay)
        }
        try files.removeItem(at: link)
        #expect(try Data(contentsOf: outside) == protected)
        #expect(runtime.snapshotSessionIdentity != nil && runtime.snapshotSessionIdentity != restored)
        #expect(runtime.game?.id == game.id && runtime.inputReplayMode == .idle && runtime.paused)
        #expect(try ReplayPicture(runtime, inspectDSTiles: true) == recordedPicture)
        try liveFiles.expectLiveFilesUnchanged("Recovery left the live profile intact", afterRemount: true)
    }

    @Test @MainActor
    func cancelingDSReplayAfterDetachingRemountsLiveProgress() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-replay-detach-cancel-\(UUID())")
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let generator = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: "Tests/build-ds-save-fixture.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [generator.path, folder.path]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)

        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let fixture = folder.appending(path: "Save Readback Probe.nds")
        let game = try #require(try Library(paths: paths).insert([fixture]))
        let battery = paths.dsBatteryURL(game)
        try files.createDirectory(at: battery.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xFF, count: 512 * 1024).write(to: battery)
        let launch = MacGameLaunch(game: game, paths: paths, link: nil, printer: false, dsLink: nil,
                                   pocketWalker: nil, retainedGBSaveLock: nil)
        let lifecycle = MacSessionLifecycle()
        let replay = InputReplaySession()
        let video = MacVideoPresentation()
        defer {
            lifecycle.detachCore(closing: true)
            lifecycle.clearSaveOwnership()
            replay.endGame()
        }
        let retirement = MacSessionLifecycle.Retirement(replay: replay, performance: nil, quiesce: {},
                                                        receiveAcceptedFrames: {}, recordingPicture: { nil },
                                                        clearPresentation: { nil })
        try await lifecycle.openInBackground(launch, presentation: .raster, retirement: retirement,
                                             requireSnapshotIdle: {}) { _, prepared in
            lifecycle.install(prepared)
            replay.setGame(compatibility: prepared.compatibility, romID: prepared.romID,
                           systemID: prepared.replaySystemID, dsPaths: prepared.dsPaths)
            video.begin(platform: .ds, performance: prepared.performance,
                        directMetal: false, softwareMetal: false)
            if let image = prepared.bootFrame.image { video.present(image) }
        }
        let outgoing = try #require(lifecycle.session)
        let priorPicture = try #require(video.frame?.full)
        let target = try #require(lifecycle.cartridgeSaves.targets.first)
        let memoryIDs = lifecycle.cartridgeSaves.targets.map(\.id)
        let recorded = try await outgoing.command { core in
            for _ in 0..<8 {
                if let failure = CoreFrameExecution.run(core) { throw failure }
            }
            return try InputReplayCoreCheckpoint.capture(in: core, memoryIDs: memoryIDs)
        }
        let identity = try replay.identity(cheats: [])
        var file = try InputReplay(coreID: identity.compatibility.buildID, romID: identity.content,
                                   initialState: recorded.state, initialMemory: recorded.memory)
        file.append(Joypad.right.input)
        let input = folder.appending(path: "Recorded.hhreplay")
        try file.write(to: input)

        var changedBattery = try #require(recorded.memory[target.id])
        try #require(changedBattery.indices.contains(0x065432))
        changedBattery[0x065432] = 0x5E
        let liveBattery = changedBattery
        try #require(try await outgoing.command { core in
            guard CoreSessionData.writeMemory(liveBattery, id: target.id, to: core) else { return false }
            if let failure = CoreFrameExecution.run(core) { throw failure }
            return CoreSessionData.readMemory(target.id, from: core) == liveBattery
        })

        let operation = try lifecycle.beginCoreOperation()
        defer { lifecycle.finishCoreOperation(operation) }
        var replayTask: Task<Void, any Error>?
        var detached = false
        var attached = false
        let transition = InputReplaySession.CoreTransition(
            session: outgoing, lifecycle: lifecycle, operationID: operation, video: video,
            microphone: DSMicrophoneController(), drainFrames: { try await outgoing.command { _ in () } },
            detachCore: {
                lifecycle.detachCore(closing: false)
                detached = true
                replayTask?.cancel()
            },
            attachPlayback: { _ in attached = true },
            clearGame: { Issue.record("Canceling a DS replay discarded the live game.") }
        )
        let starting = Task { @MainActor in
            try await replay.startPlaybackInBackground(identity, from: input, paused: true, speed: 2, game: game,
                                                       cheats: [], transition: transition) {
                Issue.record("Canceled DS replay published playback state.")
            }
        }
        replayTask = starting
        let result = await starting.result
        replayTask = nil

        try #require(throws: CancellationError.self) { try result.get() }
        #expect(detached && attached)
        let restored = try #require(lifecycle.session)
        #expect(restored.id != outgoing.id)
        #expect(replay.mode == .idle && !replay.isIsolatedDSPlayback)
        #expect(video.frame?.full === priorPicture)
        #expect(try Data(contentsOf: target.url) == liveBattery)
        #expect((try? SaveProfileAccess(target.url.deletingLastPathComponent())) == nil)
    }

    @MainActor
    private func replayCommandBehindCoreGate(_ runtime: Runtime, mode: InputReplayMode, cancel: Bool = false,
                                             _ action: @escaping @MainActor () async throws -> Void) async throws -> Result<Void, any Error> {
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        let advanced = runtime.completedCoreFrames
        let command = Task { @MainActor in try await action() }
        do {
            try await waitForMacCoreTestCondition("The replay command blocked the main run loop while the core was busy") {
                gate.isHoldingWorker && runtime.isGameTransitionInProgress && probe.ticks >= 4
            }
            #expect(runtime.inputReplayMode == mode && runtime.completedCoreFrames == advanced)
        } catch {
            gate.release()
            _ = await command.result
            throw error
        }
        if cancel { command.cancel() }
        gate.release()
        let result = await command.result
        #expect(!runtime.isGameTransitionInProgress)
        return result
    }

    @Test @MainActor
    func timerInputReplayKeepsMainRunLoopResponsiveAndRetriesCanceledPlayback() async throws {
        let fixture = ReplayFixture.gb
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/\(fixture.rawValue)")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-replay-worker-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(game)
        fixture.prepare(runtime)
        try #require(runtime.paused)
        let replay = folder.appending(path: "Queued").appendingPathExtension(InputReplay.pathExtension)
        try await runtime.startInputRecordingInBackground(to: replay)
        fixture.interact(runtime)
        let steppedFrames = runtime.inputReplayFrame
        try #require(steppedFrames == fixture.replayFrames)
        let recordedAt = runtime.completedCoreFrames
        let probe = MainRunLoopProbe()
        defer { probe.stop() }

        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            runtime.togglePause()
            let resumedAt = probe.ticks
            try await waitForMacCoreTestCondition("The run loop stopped while an input recording frame waited for the core") {
                gate.isHoldingWorker && runtime.hasPendingInputReplayFrame && probe.ticks >= resumedAt + 4
            }
            #expect(!runtime.paused && runtime.inputReplayMode == .recording)
            #expect(runtime.inputReplayFrame == steppedFrames)
            #expect(runtime.completedCoreFrames == recordedAt)

            gate.release()
            try await waitForMacCoreTestCondition("The input recording did not commit a frame after the core ran") {
                runtime.inputReplayFrame > steppedFrames && runtime.completedCoreFrames > recordedAt
            }
            runtime.togglePause()
            try #require(runtime.paused)
        }
        try await waitForMacCoreTestCondition("The paused recording did not settle") { !runtime.hasPendingInputReplayFrame }
        let beforeRecordedStep = runtime.inputReplayFrame
        try #require(runtime.requestFrameStep(input: Joypad.right.input))
        try await waitForMacCoreTestCondition("The paused recording did not acknowledge its requested frame") {
            !runtime.frameStepInProgress
        }
        #expect(runtime.paused && runtime.inputReplayFrame == beforeRecordedStep + 1)
        let recordedFrames = runtime.inputReplayFrame
        #expect(runtime.completedCoreFrames == recordedAt + UInt64(recordedFrames - steppedFrames))
        let expected = try ReplayPicture(runtime, inspectDSTiles: false)
        try await runtime.stopInputRecordingInBackground()
        let recording = try InputReplay.read(from: replay)
        #expect(recording.frameCount == recordedFrames)
        #expect(recording.finalFrameDigest != nil)

        try await runtime.playInputReplayInBackground(from: replay)
        try #require(runtime.paused && runtime.inputReplayMode == .playing)
        #expect(runtime.inputReplayFrameCount == recordedFrames)
        let playbackAt = runtime.completedCoreFrames
        do {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            runtime.togglePause()
            let resumedAt = probe.ticks
            try await waitForMacCoreTestCondition("The run loop stopped while an input playback frame waited for the core") {
                gate.isHoldingWorker && runtime.hasPendingInputReplayFrame && probe.ticks >= resumedAt + 4
            }
            #expect(!runtime.paused)
            #expect(runtime.inputReplayFrame == 0)
            #expect(runtime.completedCoreFrames == playbackAt)

            runtime.togglePause()
            try #require(gate.isHoldingWorker && runtime.paused, "Pausing replay waited for the blocked core")
        }
        try await waitForMacCoreTestCondition("The paused playback did not retire its queued frame") { !runtime.hasPendingInputReplayFrame }
        #expect(runtime.inputReplayFrame == 0 && runtime.inputReplayMode == .playing)
        #expect(runtime.completedCoreFrames == playbackAt)

        try #require(runtime.requestFrameStep())
        try await waitForMacCoreTestCondition("Paused input playback did not acknowledge the requested frame") {
            !runtime.frameStepInProgress
        }
        #expect(runtime.paused && runtime.inputReplayFrame == 1 && runtime.completedCoreFrames == playbackAt + 1)
        runtime.togglePause()
        try await waitForMacCoreTestCondition("Resumed input playback did not finish", timeout: .seconds(5)) {
            runtime.inputReplayMode == .finished
        }
        #expect(runtime.paused && runtime.inputReplayFrame == recordedFrames)
        #expect(runtime.completedCoreFrames == playbackAt + UInt64(recordedFrames))
        #expect(runtime.status?.contains("最后一帧一致") == true)
        #expect(try ReplayPicture(runtime, inspectDSTiles: false) == expected)
        try await runtime.stopInputReplayInBackground()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_DS_REPLAY_CANDIDATE"] != nil ||
                       ProcessInfo.processInfo.environment["HANDHELD_DS_REPLAY_VERIFIED_CORES"] != nil)) @MainActor
    fileprivate func historicalDSReplayMatchesUnifiedCore() async throws {
        let environment = ProcessInfo.processInfo.environment
        let originalCoreDirectory = environment["HANDHELD_CORES"]
        defer { HistoricalDSReplay.setCoreDirectory(originalCoreDirectory) }
        let worktree = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let legacySources = environment["HANDHELD_DS_REPLAY_LEGACY_CORES"].map { URL(fileURLWithPath: $0) }
            ?? worktree.appending(path: "Cores/arm64")
        let evidence = environment["HANDHELD_DS_REPLAY_EVIDENCE"].map { URL(fileURLWithPath: $0) }
        let files = FileManager.default
        let temporary = files.temporaryDirectory.appending(path: "handheld-ds-replay-cores-\(UUID())")
        let legacyCores = temporary.appending(path: "Legacy")
        let temporaryCores = temporary.appending(path: "Candidate")
        try files.createDirectory(at: legacyCores, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temporary) }
        for core in [ROMPlatform.dsClockCore, DSResolution.coreName] {
            try files.createSymbolicLink(at: legacyCores.appending(path: core),
                                         withDestinationURL: legacySources.appending(path: core))
        }
        let verifiedCores = environment["HANDHELD_DS_REPLAY_VERIFIED_CORES"].map { URL(fileURLWithPath: $0) }
        let candidateCores = verifiedCores ?? temporaryCores
        let candidate: URL
        if verifiedCores != nil {
            candidate = candidateCores.appending(path: ROMPlatform.dsUnifiedCore)
        } else {
            candidate = URL(fileURLWithPath: try #require(environment["HANDHELD_DS_REPLAY_CANDIDATE"]))
            try files.createDirectory(at: temporaryCores, withIntermediateDirectories: false)
        }
        if let evidence { try files.createDirectory(at: evidence, withIntermediateDirectories: true) }
        let candidateDigest = SHA256.hash(data: try Data(contentsOf: candidate, options: .mappedIfSafe))
        if verifiedCores != nil {
            try #require(CoreArtifactProvenance.verified(at: candidate, digest: candidateDigest) != nil,
                         "The unified core must have a receipt for the same artifact bytes.")
        } else {
            for core in [ROMPlatform.dsClockCore, DSResolution.coreName] {
                try files.createSymbolicLink(at: temporaryCores.appending(path: core), withDestinationURL: candidate)
            }
        }

        for resolution in DSResolution.allCases {
            let name = resolution == .native ? ROMPlatform.dsClockCore : DSResolution.coreName
            let legacy = legacyCores.appending(path: name)
            let legacyBuild = SHA256.hash(data: try Data(contentsOf: legacy, options: .mappedIfSafe)).description
            try #require(legacyBuild != candidateDigest.description)
            for interpreter in [false, true] {
                let mode = "\(resolution.rawValue)x-\(interpreter ? "interpreter-preferred" : "default-preference")"
                let migration = HistoricalDSReplay(legacyCores: legacyCores, candidateCores: candidateCores,
                    legacyBuild: legacyBuild, candidateBuild: candidateDigest.description,
                    usesVerifiedCore: verifiedCores != nil, mode: mode, evidence: evidence)
                try await verifyInputReplay(.ds, resolution: resolution, interpreter: interpreter, historical: migration)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_DS_ACCESSORY_PREVIOUS_CORES"] != nil))
    @MainActor
    func previousUnifiedDSReplaysSurviveAccessoryConsolidation() async throws {
        let environment = ProcessInfo.processInfo.environment
        let original = environment["HANDHELD_CORES"]
        defer { HistoricalDSReplay.setCoreDirectory(original) }
        let previousPath = try #require(environment["HANDHELD_DS_ACCESSORY_PREVIOUS_CORES"])
        let previous = URL(fileURLWithPath: previousPath, isDirectory: true)
        let candidate = try StudioPaths().core(ROMPlatform.dsUnifiedCore)
        let candidateCores = candidate.deletingLastPathComponent()
        let oldCore = previous.appending(path: ROMPlatform.dsUnifiedCore)
        let oldID = SHA256.hash(data: try Data(contentsOf: oldCore, options: .mappedIfSafe))
        let newID = SHA256.hash(data: try Data(contentsOf: candidate, options: .mappedIfSafe))
        try #require(oldID != newID)
        let probe = environment["HANDHELD_DS_ACCESSORY_REPLAY_PROBE"] == "1"
        if !probe {
            try #require(CoreArtifactProvenance.verified(at: candidate, digest: newID) != nil)
            try #require(CoreArtifactProvenance.verified(at: oldCore, digest: oldID) != nil)
        }
        for resolution in DSResolution.allCases {
            for interpreter in [false, true] {
                let migration = HistoricalDSReplay(legacyCores: previous, candidateCores: candidateCores,
                    legacyBuild: oldID.description, candidateBuild: newID.description,
                    usesVerifiedCore: !probe, mode: "\(resolution.rawValue)x-interpreter-\(interpreter)",
                    evidence: nil, verifiesPortableSnapshots: !probe)
                try await verifyInputReplay(.ds, resolution: resolution, interpreter: interpreter, historical: migration)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_DS_PREVIOUS_SPECIALIZED_CORES"] != nil &&
                       ProcessInfo.processInfo.environment["HANDHELD_DS_NEW_SPECIALIZED_CORES"] != nil))
    @MainActor
    func rebuiltSpecializedDSReplaysKeepThePreviousRendererCohorts() async throws {
        let environment = ProcessInfo.processInfo.environment
        let priorOverride = environment["HANDHELD_CORES"]
        defer { HistoricalDSReplay.setCoreDirectory(priorOverride) }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-specialized-ds-replay-\(UUID())")
        defer { try? files.removeItem(at: folder) }

        let cores = [ROMPlatform.dsClockCore, DSResolution.coreName]
        func specializedCores(environmentKey: String, subfolder: String) throws -> URL {
            let source = URL(fileURLWithPath: try #require(environment[environmentKey]), isDirectory: true)
            let destination = folder.appending(path: subfolder)
            try files.createDirectory(at: destination, withIntermediateDirectories: true)
            // Keep the default unified loader outside these fixtures.
            for item in cores + [".provenance"] {
                try files.createSymbolicLink(at: destination.appending(path: item), withDestinationURL: source.appending(path: item))
            }
            return destination
        }

        let previous = try specializedCores(environmentKey: "HANDHELD_DS_PREVIOUS_SPECIALIZED_CORES", subfolder: "Previous")
        let candidate = try specializedCores(environmentKey: "HANDHELD_DS_NEW_SPECIALIZED_CORES", subfolder: "Candidate")
        for resolution in DSResolution.allCases {
            let name = resolution == .native ? ROMPlatform.dsClockCore : DSResolution.coreName
            let previousCore = previous.appending(path: name)
            let candidateCore = candidate.appending(path: name)
            let oldID = SHA256.hash(data: try Data(contentsOf: previousCore, options: .mappedIfSafe))
            let newID = SHA256.hash(data: try Data(contentsOf: candidateCore, options: .mappedIfSafe))
            try #require(oldID != newID)
            try #require(CoreArtifactProvenance.verified(at: previousCore, digest: oldID) != nil)
            try #require(CoreArtifactProvenance.verified(at: candidateCore, digest: newID) != nil)
            for interpreter in [false, true] {
                let migration = HistoricalDSReplay(legacyCores: previous, candidateCores: candidate,
                    legacyBuild: oldID.description, candidateBuild: newID.description, usesVerifiedCore: true,
                    mode: "specialized-\(resolution.rawValue)x-interpreter-\(interpreter)", evidence: nil,
                    verifiesPortableSnapshots: true)
                try await verifyInputReplay(.ds, resolution: resolution, interpreter: interpreter, historical: migration)
            }
        }
    }

    @Test(arguments: [false, true]) @MainActor
    func closePreservesBatteryWhenInputReplayDestinationDisappears(quitWhileClosing: Bool) async throws {
        let fixture = ReplayFixture.gbc
        let rom = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/\(fixture.rawValue)")
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-replay-close-\(UUID())", directoryHint: .isDirectory)
        let files = FileManager.default
        let destination = folder.appending(path: "Replay", directoryHint: .isDirectory)
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true

        let replay = destination.appending(path: "Language.hhreplay")
        let moved = folder.appending(path: "Moved Replay", directoryHint: .isDirectory)
        defer {
            if files.fileExists(atPath: moved.path) { try? files.moveItem(at: moved, to: destination) }
            runtime.terminate()
        }

        try await runtime.openInBackground(game)
        fixture.prepare(runtime)
        let before = folder.appending(path: "Before.sav")
        try await runtime.exportSave(to: before)
        try await runtime.startInputRecordingInBackground(to: replay)
        fixture.interact(runtime)
        let current = folder.appending(path: "Current.sav")
        try await runtime.exportSave(to: current)
        let expected = try Data(contentsOf: current)
        let expectedPicture = try ReplayPicture(runtime, inspectDSTiles: false)
        let originalSession = try #require(runtime.snapshotSessionIdentity)
        #expect(try Data(contentsOf: before) != expected)

        let battery = paths.classicBatteryURL(game)
        #expect(!files.fileExists(atPath: battery.path))
        if quitWhileClosing {
            try await cancelReplayCloseBeforeWriting(runtime)
            #expect(runtime.snapshotSessionIdentity == originalSession && runtime.paused)
            #expect(runtime.inputReplayMode == .recording && runtime.inputReplayFrame == fixture.replayFrames)
            #expect(!files.fileExists(atPath: replay.path))
        }
        try files.moveItem(at: destination, to: moved)
        if quitWhileClosing {
            await #expect(throws: (any Error).self) { try await runtime.finishForApplicationTermination() }
        } else {
            await #expect(throws: (any Error).self) { try await runtime.closeInBackground() }
        }
        #expect(runtime.snapshotSessionIdentity == originalSession)
        #expect(runtime.inputReplayMode == .recording && runtime.inputReplayFrame == fixture.replayFrames)
        #expect((try? Data(contentsOf: battery)) == expected)

        try files.moveItem(at: moved, to: destination)
        if quitWhileClosing {
            let gate = MacCoreWorkerGate()
            defer { gate.release() }
            try await gate.waitUntilHeld()
            let close = Task { @MainActor in try await runtime.closeInBackground() }
            do {
                try await waitForMacCoreTestCondition("The recording close did not wait for the core gate") {
                    runtime.isRetiringGame && gate.isHoldingWorker
                }
            } catch {
                gate.release()
                _ = await close.result
                throw error
            }
            let termination = Task { @MainActor in try await runtime.finishForApplicationTermination() }
            await Task.yield()
            gate.release()
            try await close.value
            try await termination.value
        } else {
            try await runtime.closeInBackground()
        }
        #expect(runtime.game == nil)
        #expect(try InputReplay.read(from: replay).frameCount == fixture.replayFrames)

        try await runtime.openInBackground(game)
        try await runtime.exportSave(to: current)
        #expect(try Data(contentsOf: current) == expected)
        runtime.togglePause()
        try await runtime.playInputReplayInBackground(from: replay)
        advance(runtime, frames: fixture.replayFrames)
        #expect(runtime.status?.contains("最后一帧一致") == true)
        #expect(try ReplayPicture(runtime, inspectDSTiles: false) == expectedPicture)
        try await runtime.stopInputReplayInBackground()
    }

    @MainActor
    private func cancelReplayCloseBeforeWriting(_ runtime: Runtime) async throws {
        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        let close = Task { @MainActor in try await runtime.closeInBackground() }
        do {
            try await waitForMacCoreTestCondition("Closing an input recording blocked the run loop before writing") {
                gate.isHoldingWorker && runtime.isGameTransitionInProgress && probe.ticks >= 4
            }
        } catch {
            gate.release()
            _ = await close.result
            throw error
        }
        close.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await close.value }
        #expect(!runtime.isGameTransitionInProgress)
    }

    @Test(arguments: [false, true]) @MainActor
    func backgroundCloseDiscardsDSReplayWithoutRemountingTheLiveProfile(finished: Bool) async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-close-ds-replay-\(UUID())", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: folder) }
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/quina.nds")
        let paths = StudioPaths(data: folder.appending(path: "Studio"))
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rom]))
        let player = Runtime(paths: paths)
        player.muted = true
        defer { player.terminate() }

        try await player.openInBackground(game)
        ReplayFixture.ds.prepare(player)
        let replay = folder.appending(path: "Quina.hhreplay")
        try await player.startInputRecordingInBackground(to: replay)
        ReplayFixture.ds.interact(player)
        try await player.stopInputRecordingInBackground()

        let replayFiles = try DSReplayFiles(paths: paths, game: game)
        try await player.playInputReplayInBackground(from: replay)
        let clone = try replayFiles.modifyPlaybackCopy()
        // The live core has flushed its firmware and virtual SD while entering playback.
        let liveFiles = try DSReplayFiles(paths: paths, game: game)
        advance(player, frames: finished ? ReplayFixture.ds.replayFrames : 2)
        #expect(player.inputReplayMode == (finished ? .finished : .playing))
        try liveFiles.expectLiveFilesUnchanged("The isolated replay left the live profile intact")

        // Only the isolated core should be necessary for shutdown. Moving the live
        // profile makes any accidental attempt to reopen it observable.
        let system = try paths.dsSystemProfile.workingDirectory(language: game.dsFirmwareLanguage)
        let saves = paths.gameDirectory(game)
        let parkedSystem = folder.appending(path: "Parked System", directoryHint: .isDirectory)
        let parkedSaves = folder.appending(path: "Parked Saves", directoryHint: .isDirectory)
        try files.moveItem(at: system, to: parkedSystem)
        try files.moveItem(at: saves, to: parkedSaves)

        let gate = MacCoreWorkerGate()
        defer { gate.release() }
        try await gate.waitUntilHeld()
        let probe = MainRunLoopProbe()
        defer { probe.stop() }
        let close = Task { @MainActor in try await player.closeInBackground() }
        do {
            try await waitForMacCoreTestCondition("The DS close did not yield while its isolated core was busy") {
                gate.isHoldingWorker && player.isRetiringGame && probe.ticks >= 4
            }
            #expect(files.fileExists(atPath: clone.path))
            #expect((try? SaveProfileAccess(parkedSaves)) == nil)
        } catch {
            gate.release()
            _ = await close.result
            throw error
        }
        let termination = finished ? Task { @MainActor in try await player.finishForApplicationTermination() } : nil
        await Task.yield()
        gate.release()
        try await close.value
        try await termination?.value

        #expect(player.game == nil)
        #expect(player.inputReplayMode == .idle)
        #expect(!files.fileExists(atPath: clone.path))
        #expect(!files.fileExists(atPath: system.path))
        #expect(!files.fileExists(atPath: saves.path))
        #expect((try? SaveProfileAccess(parkedSaves)) != nil)
        try files.moveItem(at: parkedSystem, to: system)
        try files.moveItem(at: parkedSaves, to: saves)
        try liveFiles.expectLiveFilesUnchanged("Closing the isolated core did not remount or write the live profile")
    }

    @MainActor
    private func verifyInputReplay(_ fixture: ReplayFixture, resolution: DSResolution,
                                   language: DSFirmwareLanguage = .firmware, interpreter: Bool = false,
                                   historical: HistoricalDSReplay? = nil) async throws {
        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures", directoryHint: .isDirectory)
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "handheld-input-replay-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourcePaths = StudioPaths(data: folder.appending(path: "Recording"))
        let playerPaths = StudioPaths(data: folder.appending(path: "Playback"))
        let library = Library(paths: sourcePaths)
        let imported = try #require(try library.insert([fixtures.appending(path: fixture.rawValue)]))
        if resolution != .native { try library.setDSResolution(resolution, for: imported) }
        if language != .firmware { try library.setDSFirmwareLanguage(language, for: imported) }
        if interpreter { try library.setDSInterpreter(true, for: imported) }
        let reopened = Library(paths: sourcePaths)
        let game = try #require(reopened.games.first { $0.id == imported.id })
        #expect(game.dsFirmwareLanguage == language)
        #expect((game.preferredDSInterpreter == true) == interpreter)
        let replay = folder.appending(path: "Game").appendingPathExtension(InputReplay.pathExtension)
        let recorder = Runtime(paths: sourcePaths)
        let player = Runtime(paths: playerPaths)
        recorder.muted = true
        player.muted = true
        defer {
            player.terminate()
            recorder.terminate()
        }

        if fixture == .ds {
            // Normal DS shutdown initializes the Wi-Fi settings and the virtual SD card image.
            // Give both profiles that initial boot before checking which files the replay changes.
            for (runtime, cores) in [(recorder, historical?.legacyCores), (player, historical?.candidateCores)] {
                if let cores { HistoricalDSReplay.setCoreDirectory(cores.path) }
                try await runtime.openInBackground(game)
                fixture.prepare(runtime)
                try await runtime.closeInBackground()
            }
        }

        if let historical { HistoricalDSReplay.setCoreDirectory(historical.legacyCores.path) }
        try await recorder.openInBackground(game)
        if fixture == .ds { #expect(recorder.dsResolution == resolution) }
        fixture.prepare(recorder)
        if let historical, historical.verifiesPortableSnapshots {
            try await recorder.saveSnapshot(1)
            let source = sourcePaths.gameDirectory(game).appending(path: "Slot 1.state")
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: source, options: .mappedIfSafe))
            #expect(snapshot.coreID == historical.legacyBuild && snapshot.coreStateFormat == .melonDS)
            let saves = playerPaths.gameDirectory(game)
            try FileManager.default.copyItem(at: source, to: saves.appending(path: "Slot 1.state"))
        }
        #expect(recorder.supportsInputReplay)
        try await recorder.startInputRecordingInBackground(to: replay)
        #expect(recorder.inputReplayMode == .recording)
        fixture.interact(recorder)
        try await recorder.stopInputRecordingInBackground()
        #expect(recorder.inputReplayMode == .idle)
        let expected = try ReplayPicture(recorder, inspectDSTiles: fixture == .ds)
        if let historical {
            try #require(try InputReplay.read(from: replay).coreID == historical.legacyBuild,
                         "The recorder must use the intended legacy artifact.")
            try await recorder.playInputReplayInBackground(from: replay)
            advance(recorder, frames: fixture.replayFrames)
            try #require(recorder.status?.contains("最后一帧一致") == true, "The legacy core must pass its own replay.")
            try await recorder.stopInputReplayInBackground()
        }
        try await recorder.closeInBackground()

        if let historical { HistoricalDSReplay.setCoreDirectory(historical.candidateCores.path) }
        try await player.openInBackground(game)
        if historical?.verifiesPortableSnapshots == true {
            #expect(player.slots.map(\.id) == [1])
            player.togglePause()
            try await player.loadSnapshot(1)
            fixture.interact(player)
            #expect(try ReplayPicture(player, inspectDSTiles: true) == expected)
            try await player.closeInBackground()
            try await player.openInBackground(game)
        }
        fixture.prepare(player)
        if let historical, historical.usesVerifiedCore {
            let identity = folder.appending(path: "Candidate identity").appendingPathExtension(InputReplay.pathExtension)
            try await player.startInputRecordingInBackground(to: identity)
            advance(player, frames: 1)
            try await player.stopInputRecordingInBackground()
            try #require(try InputReplay.read(from: identity).coreID == historical.candidateBuild,
                         "The playback runtime must select the genuine unified artifact.")
            advance(player, frames: fixture.replayFrames - 1)
        } else {
            advance(player, frames: fixture.replayFrames)
        }
        let checkpoint = try ReplayPicture(player, inspectDSTiles: fixture == .ds)
        #expect(expected.full != checkpoint.full)
        if fixture == .ds {
            #expect(expected.upperTile != checkpoint.upperTile)
            #expect(expected.lowerTile != checkpoint.lowerTile)
        }

        let playerSave = playerPaths.gameDirectory(game).appending(path: "Game.sav")
        let recordedSave = sourcePaths.gameDirectory(game).appending(path: "Game.sav")
        let originalSave: SHA256.Digest?
        if fixture == .gbc {
            let backup = folder.appending(path: "English.sav")
            try await player.exportSave(to: backup)
            originalSave = SHA256.hash(data: try Data(contentsOf: backup))
            #expect(SHA256.hash(data: try Data(contentsOf: recordedSave)) != originalSave)
        } else {
            originalSave = nil
        }
        let dsFiles = fixture == .ds ? try DSReplayFiles(paths: playerPaths, game: game) : nil

        let playback: URL
        let originalReplaySHA = historical?.usesVerifiedCore == true
            ? SHA256.hash(data: try Data(contentsOf: replay, options: .mappedIfSafe)) : nil
        if let historical, !historical.usesVerifiedCore {
            await #expect(throws: InputReplaySessionIssue.incompatibleRecording) {
                try await player.playInputReplayInBackground(from: replay)
            }
            #expect(player.inputReplayMode == .idle)
            playback = try historical.playbackCopy(of: replay, in: folder)
        } else {
            playback = replay
        }
        try await player.playInputReplayInBackground(from: playback)
        #expect(player.paused)
        #expect(player.inputReplayMode == .playing)
        #expect(player.inputReplayFrameCount == fixture.replayFrames)
        let dsClone = try dsFiles?.modifyPlaybackCopy()
        try dsFiles?.expectLiveFilesUnchanged("After the isolated session opens")
        advance(player, frames: fixture.replayFrames, input: Joypad.b.input)
        #expect(player.inputReplayMode == .finished)
        #expect(player.inputReplayFrame == fixture.replayFrames)
        #expect(player.status?.contains("最后一帧一致") == true)
        let actual = try ReplayPicture(player, inspectDSTiles: fixture == .ds)
        #expect(actual == expected)
        try dsFiles?.expectLiveFilesUnchanged("After advancing the isolated session")
        try await player.stopInputReplayInBackground()
        #expect(player.inputReplayMode == .idle)
        #expect(player.paused)
        #expect(try ReplayPicture(player, inspectDSTiles: fixture == .ds) == checkpoint)
        try dsFiles?.expectLiveFilesUnchanged("After reopening the live session", afterRemount: true)
        if let dsClone {
            #expect(!FileManager.default.fileExists(atPath: dsClone.path))
        }
        if let originalReplaySHA {
            #expect(SHA256.hash(data: try Data(contentsOf: replay, options: .mappedIfSafe)) == originalReplaySHA)
        }
        if let historical { try historical.report(replay, actual: actual.full) }

        if language != .firmware {
            try reopened.setDSFirmwareLanguage(.english, for: game)
            let english = try #require(reopened.games.first { $0.id == game.id })
            try await player.openInBackground(english)
            await #expect(throws: (any Error).self) { try await player.playInputReplayInBackground(from: replay) }
            #expect(player.inputReplayMode == .idle)
            #expect(try playerPaths.dsSystemProfile.workingDirectory(language: .japanese) !=
                    playerPaths.dsSystemProfile.workingDirectory(language: .english))
        }

        if let originalSave {
            let backup = folder.appending(path: "After replay.sav")
            try await player.exportSave(to: backup)
            #expect(SHA256.hash(data: try Data(contentsOf: backup)) == originalSave)

            try await player.playInputReplayInBackground(from: replay)
            advance(player, frames: fixture.replayFrames - 1)
            #expect(player.inputReplayMode == .playing)
            try await player.closeInBackground()
            #expect(SHA256.hash(data: try Data(contentsOf: playerSave)) == originalSave)
        }

        if fixture == .gb {
            let other = try #require(try library.insert([fixtures.appending(path: "dmg-acid2.gb")]))
            try await player.openInBackground(other)
            player.togglePause()
            advance(player, frames: 70)
            let otherPicture = try ReplayPicture(player, inspectDSTiles: false)
            await #expect(throws: (any Error).self) { try await player.playInputReplayInBackground(from: replay) }
            #expect(player.inputReplayMode == .idle)
            #expect(try ReplayPicture(player, inspectDSTiles: false) == otherPicture)
        }
    }
}

private struct HistoricalDSReplay {
    let legacyCores: URL
    let candidateCores: URL
    let legacyBuild: String
    let candidateBuild: String
    let usesVerifiedCore: Bool
    let mode: String
    let evidence: URL?
    var verifiesPortableSnapshots = false

    static func setCoreDirectory(_ path: String?) {
        if let path { setenv("HANDHELD_CORES", path, 1) }
        else { unsetenv("HANDHELD_CORES") }
    }

    func playbackCopy(of url: URL, in folder: URL) throws -> URL {
        let original = try InputReplay.read(from: url)
        try #require(original.coreID == legacyBuild, "The recorder must use the intended legacy artifact.")
        try #require(original.finalFrameDigest != nil)
        // Preserve the ROM, settings identity, guest state, input and picture digest. Only
        // the scratch copy's core ID and derived file checksum bypass the strict replay gate.
        var copy = try InputReplay(coreID: candidateBuild, romID: original.romID, initialState: original.initialState,
                                   initialMemory: original.initialMemory)
        copy.finalFrameDigest = original.finalFrameDigest
        var cursor = original.makeCursor()
        while let frame = cursor.next() {
            let appended = copy.append(frame)
            try #require(appended)
        }
        let destination = folder.appending(path: "Candidate").appendingPathExtension(InputReplay.pathExtension)
        try copy.write(to: destination)
        return destination
    }

    func report(_ url: URL, actual: SHA256.Digest) throws {
        let original = try InputReplay.read(from: url)
        let frameDigest = try #require(original.finalFrameDigest)
        let digest = frameDigest.map { String(format: "%02x", $0) }.joined()
        if let evidence {
            let destination = evidence.appending(path: mode).appendingPathExtension(InputReplay.pathExtension)
            try Data(contentsOf: url, options: .mappedIfSafe).write(to: destination, options: .atomic)
        }
        print("Historical DS replay \(mode), \(original.frameCount) frames, source \(legacyBuild), "
              + "candidate \(candidateBuild), recorded frame \(digest), played pixel \(actual), "
              + (usesVerifiedCore ? "verified original" : "QA copy"))
    }
}

private struct DSReplayFiles {
    private static let dldiImage = "melonDS DS/dldi_sd_card.bin"

    private let system: URL
    private let saves: URL
    private let marker = "replay-test-\(UUID()).txt"
    private let originalSystem: [String: SHA256.Digest]
    private let originalSaves: [String: SHA256.Digest]
    private let originalSavesAfterRemount: [String: SHA256.Digest]
    private let priorTemporaryItems: Set<String>

    init(paths: StudioPaths, game: Game) throws {
        system = try paths.dsSystemProfile.workingDirectory(language: game.dsFirmwareLanguage)
        saves = paths.gameDirectory(game)
        try Data("Live DS system profile".utf8).write(to: system.appending(path: marker))
        try Data("Live DS game save".utf8).write(to: saves.appending(path: marker))
        originalSystem = try Self.digests(under: system)
        originalSaves = try Self.digests(under: saves)
        originalSavesAfterRemount = try Self.digests(under: saves, normalizingRemount: true)
        let files = FileManager.default
        priorTemporaryItems = Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path))
    }

    func modifyPlaybackCopy() throws -> URL {
        let files = FileManager.default
        let additions = Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path))
            .subtracting(priorTemporaryItems)
        // The unique marker distinguishes this replay's clone from unrelated temporary directories.
        let clone = try #require(additions.map { files.temporaryDirectory.appending(path: $0) }.first {
            files.fileExists(atPath: $0.appending(path: "System").appending(path: marker).path)
        })
        let copiedSystem = clone.appending(path: "System").appending(path: marker)
        let disposableSave = clone.appending(path: "Saves").appending(path: marker)
        #expect(try Data(contentsOf: copiedSystem) == Data(contentsOf: system.appending(path: marker)))
        #expect(!files.fileExists(atPath: disposableSave.path))
        try Data("Replay DS system changes".utf8).write(to: copiedSystem)
        try Data("Replay DS save changes".utf8).write(to: disposableSave)
        return clone
    }

    func expectLiveFilesUnchanged(_ phase: Comment, afterRemount: Bool = false) throws {
        let liveSystem = try Self.digests(under: system)
        let liveSaves = try Self.digests(under: saves, normalizingRemount: afterRemount)
        #expect(liveSystem == originalSystem, phase)
        #expect(liveSaves == (afterRemount ? originalSavesAfterRemount : originalSaves), phase)
    }

    private static func digests(under folder: URL, normalizingRemount: Bool = false) throws -> [String: SHA256.Digest] {
        var result: [String: SHA256.Digest] = [:]
        for relativePath in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appending(path: relativePath)
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
                result[relativePath] = normalizingRemount && relativePath == dldiImage
                    ? digestAfterDLDIRemount(bytes)
                    : SHA256.hash(data: bytes)
            }
        }
        return result
    }

    private static func digestAfterDLDIRemount(_ image: Data) -> SHA256.Digest {
        // Reinjecting Quina refreshes its timestamps and the FAT32 allocation search hint.
        guard let layout = quinaFATLayout(in: image) else { return SHA256.hash(data: image) }
        let entry = layout.rootEntry
        var hash = SHA256()
        var start = 0
        if let nextFreeHint = layout.nextFreeHint {
            hash.update(data: image[..<nextFreeHint])
            start = nextFreeHint + 4
        }
        hash.update(data: image[start..<(entry + 14)])
        hash.update(data: image[(entry + 18)..<(entry + 22)])
        hash.update(data: image[(entry + 26)...])
        return hash.finalize()
    }

    private static func quinaFATLayout(in image: Data) -> (rootEntry: Int, nextFreeHint: Int?)? {
        guard image.count >= 512 else { return nil }
        func littleEndian32(at offset: Int) -> Int {
            image.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) }
        }
        let partition = littleEndian32(at: 454) * 512
        guard partition + 90 <= image.count,
              image[(partition + 82)..<(partition + 90)].elementsEqual("FAT32   ".utf8) else { return nil }
        let bytesPerSector = Int(image[partition + 11]) | Int(image[partition + 12]) << 8
        let reservedSectors = Int(image[partition + 14]) | Int(image[partition + 15]) << 8
        let totalFATSectors = Int(image[partition + 16]) * littleEndian32(at: partition + 36)
        let rootCluster = littleEndian32(at: partition + 44)
        guard rootCluster >= 2 else { return nil }
        let rootOffset = partition + (reservedSectors + totalFATSectors
                                      + (rootCluster - 2) * Int(image[partition + 13])) * bytesPerSector
        guard rootOffset + 32 <= image.count,
              image[rootOffset..<(rootOffset + 11)].elementsEqual("QUINA   NDS".utf8) else { return nil }
        let fsInfoSector = Int(image[partition + 48]) | Int(image[partition + 49]) << 8
        let fsInfo = partition + fsInfoSector * bytesPerSector
        let nextFreeHint: Int?
        if [512, 1024, 2048, 4096].contains(bytesPerSector), fsInfoSector > 0, fsInfoSector < reservedSectors,
           fsInfo + 512 <= rootOffset, littleEndian32(at: fsInfo) == 0x41615252,
           littleEndian32(at: fsInfo + 484) == 0x61417272, littleEndian32(at: fsInfo + 508) == 0xaa550000 {
            nextFreeHint = fsInfo + 492
        } else {
            nextFreeHint = nil
        }
        return (rootOffset, nextFreeHint)
    }
}

private enum ReplayFixture: String, CaseIterable {
    case gb = "libbet.gb"
    case gbc = "conways-conquerors.gbc"
    case gba = "varooom-3d.gba"
    case ds = "quina.nds"

    var replayFrames: Int {
        switch self {
        case .gb: 47
        case .gbc: 20
        case .gba: 217
        case .ds: 27
        }
    }

    @MainActor
    func prepare(_ runtime: Runtime) {
        runtime.togglePause()
        advance(runtime, frames: 179)
        switch self {
        case .gb:
            press(.start, thenWait: 45, on: runtime)
        case .gba:
            break
        case .gbc:
            press(.start, thenWait: 8, on: runtime)
        case .ds:
            press(.start, thenWait: 53, on: runtime)
            touch(CGPoint(x: 110, y: 50), thenWait: 68, on: runtime)
        }
    }

    @MainActor
    func interact(_ runtime: Runtime) {
        switch self {
        case .gb:
            press(.a, thenWait: 45, on: runtime)
        case .gbc:
            press(.up, thenWait: 8, on: runtime)
            press(.a, thenWait: 8, on: runtime)
        case .gba:
            press(.a, thenWait: 90, on: runtime)
            press(.a, thenWait: 90, on: runtime)
            advance(runtime, frames: 25, input: Joypad.right.input)
            advance(runtime, frames: 8)
        case .ds:
            touch(CGPoint(x: 18, y: 99), thenWait: 23, on: runtime)
        }
    }

    @MainActor
    private func press(_ button: Joypad, thenWait wait: Int, on runtime: Runtime) {
        advance(runtime, frames: 2, input: button.input)
        advance(runtime, frames: wait)
    }

    @MainActor
    private func touch(_ position: CGPoint, thenWait wait: Int, on runtime: Runtime) {
        let size = CGSize(width: 256, height: 192)
        runtime.setTouch(position, size: size)
        advance(runtime, frames: 4)
        runtime.setTouch(nil, size: size)
        advance(runtime, frames: wait)
    }
}

private struct ReplayPicture: Equatable {
    let full: SHA256.Digest
    let upperTile: SHA256.Digest?
    let lowerTile: SHA256.Digest?

    @MainActor
    init(_ runtime: Runtime, inspectDSTiles: Bool) throws {
        let image = try #require(runtime.video.frame?.full)
        let provider = try #require(image.dataProvider?.data)
        let pixels = provider as Data
        full = SHA256.hash(data: pixels)
        if inspectDSTiles {
            let scale = runtime.dsResolution.rawValue
            try #require(image.width == 256 * scale && image.height == 384 * scale)
            upperTile = Self.digestDSTile(in: pixels, stride: image.bytesPerRow, y: 6, scale: scale)
            lowerTile = Self.digestDSTile(in: pixels, stride: image.bytesPerRow, y: 219, scale: scale)
        } else {
            upperTile = nil
            lowerTile = nil
        }
    }

    private static func digestDSTile(in pixels: Data, stride: Int, y: Int, scale: Int) -> SHA256.Digest {
        var hash = SHA256()
        for row in y * scale..<(y + 22) * scale {
            let start = row * stride + 54 * 4 * scale
            hash.update(data: pixels[start..<(start + 23 * 4 * scale)])
        }
        return hash.finalize()
    }
}

@MainActor
private func advance(_ runtime: Runtime, frames: Int, input: InputReplay.Frame? = nil) {
    for _ in 0..<frames {
        runtime.advanceOneFrame(input: input)
    }
}

private enum Joypad: UInt16 {
    case b = 0
    case start = 3
    case up = 4
    case right = 7
    case a = 8

    var input: InputReplay.Frame {
        InputReplay.Frame(buttons: 1 << rawValue, touchX: 0, touchY: 0, touchDown: false)
    }
}

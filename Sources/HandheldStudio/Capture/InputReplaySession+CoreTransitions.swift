import Foundation

@MainActor
extension InputReplaySession {
    /// A replay operation keeps the live save access even when it temporarily replaces the native core.
    @MainActor
    struct CoreTransition {
        let session: MacCoreSession
        let lifecycle: MacSessionLifecycle
        let operationID: UUID
        let video: MacVideoPresentation
        let microphone: DSMicrophoneController
        let drainFrames: () async throws -> Void
        let detachCore: () -> Void
        let attachPlayback: (MacCoreSession) -> Void
        let clearGame: () -> Void

        func checkSession() throws {
            try lifecycle.checkCoreOperation(operationID, in: session)
        }

        func closeOutgoingCore(removing directory: DSReplayDirectory? = nil) async {
            detachCore()
            await lifecycle.closeDetached(session, removing: directory)
        }

        func install(_ prepared: DSInputReplayCore.Prepared, picture: VideoFrame?, isolated: Bool) {
            lifecycle.installReplacementCore(prepared.session)
            attachPlayback(prepared.session)
            // The live renderer preference is needed when returning from the isolated core.
            if !isolated { video.updateDirectMetal(prepared.directMetal) }
            video.presentReplayPicture(picture)
        }

    }

    func recordingSource(cheats: [GameCheat], memoryIDs: [UInt32], usesDS: Bool,
                         suspendMetal: Bool) throws -> InputReplayRecordingSource {
        try InputReplayRecordingSource(identity: identity(cheats: cheats), memoryIDs: memoryIDs,
                                       usesDS: usesDS, suspendMetal: suspendMetal)
    }

    func startRecordingInBackground(_ source: InputReplayRecordingSource, to url: URL, previousSpeed: Int,
                                    transition: CoreTransition, preparePresentation: () -> Void) async throws {
        try await transition.drainFrames()
        transition.microphone.stop(in: transition.session)
        let replay = try await transition.session.command { try source.capture(in: $0) }
        // Capture may already have changed DS clock and renderer options. Complete the admitted recording.
        try transition.checkSession()
        preparePresentation()
        startRecording(replay, to: url, previousSpeed: previousSpeed)
    }

    func stopRecordingInBackground(transition: CoreTransition, dsHostClock: Bool?) async throws -> SavedRecording? {
        try await transition.drainFrames()
        try transition.checkSession()
        guard let result = try await exportRecordingInBackground(in: transition.session,
                                                                 lastFrame: transition.video.frame?.full) else { return nil }
        if let dsHostClock {
            let resumeMetal = transition.video.directMetalEnabled
            let restoredMetal = try await transition.session.command { core in
                DSInputReplayCore.restoreRecordingOptions(in: core, hostClock: dsHostClock, resumeMetal: resumeMetal)
            }
            transition.video.updateDirectMetal(restoredMetal)
        }
        return result
    }

    func finishRecordingForSynchronousClose(in session: MacCoreSession?, video: MacVideoPresentation) throws -> SavedRecording? {
        try finishRecordingForSynchronousClose(in: session) {
            guard let visible = video.metalFrame, let session else { return video.frame?.full }
            return session.access { MacPresentedFrame.metal(visible).copy(onCoreThread: $0) }
        }
    }

    func startPlaybackInBackground(_ identity: InputReplayIdentity, from url: URL, paused: Bool, speed: Int,
                                   game: Game?, cheats: [GameCheat], transition: CoreTransition,
                                   preparePresentation: () -> Void) async throws {
        let replay = try await identity.readInBackground(from: url)
        try transition.checkSession()
        try await transition.drainFrames()
        transition.microphone.stop(in: transition.session)
        let checkpoint = try await captureCheckpointInBackground(
            in: transition.session, memoryIDs: transition.lifecycle.cartridgeSaves.targets.map(\.id),
            video: transition.video, paused: paused, speed: speed)
        try transition.checkSession()
        let prepared = try PreparedPlayback(replay, returningTo: checkpoint)
        try Task.checkCancellation()
        try await transition.lifecycle.flushBattery(in: transition.session, operation: transition.operationID,
                                                     performance: transition.video.performance)
        try Task.checkCancellation()

        if let paths = dsPaths {
            let configuration = try dsConfiguration(paths: paths, game: game, cheats: cheats, transition: transition)
            try await startIsolatedPlayback(prepared, configuration: configuration, transition: transition)
        } else {
            let restored = try await prepared.applyInBackground(in: transition.session)
            try transition.checkSession()
            switch restored {
            case .applied:
                transition.video.presentReplayPicture(nil)
            case .rolledBack:
                transition.video.presentReplayPicture(checkpoint.picture)
                throw InputReplaySessionIssue.cannotStart
            case .recoveryFailed:
                await transition.closeOutgoingCore()
                transition.clearGame()
                throw InputReplaySessionIssue.cannotRecoverProgress
            }
        }
        preparePresentation()
        startPlayback(prepared)
    }

    func stopPlaybackInBackground(game: Game?, cheats: [GameCheat], transition: CoreTransition,
                                  restorePresentation: (Checkpoint) -> Void) async throws {
        guard let checkpoint = returnCheckpoint else { return }
        try await transition.drainFrames()
        if let paths = dsPaths, isIsolatedDSPlayback {
            let configuration = try dsConfiguration(paths: paths, game: game, cheats: cheats, transition: transition)
            await transition.closeOutgoingCore(removing: takeIsolatedDirectory())
            do {
                let prepared = try await configuration.reopenInBackground(checkpoint.core)
                transition.install(prepared, picture: checkpoint.picture, isolated: false)
            } catch {
                transition.clearGame()
                throw InputReplaySessionIssue.cannotRecoverProgress
            }
        } else {
            transition.microphone.stop(in: transition.session)
            let restored = try await checkpoint.restoreInBackground(in: transition.session)
            try transition.checkSession()
            guard restored else {
                await transition.closeOutgoingCore()
                transition.clearGame()
                throw InputReplaySessionIssue.cannotRecoverProgress
            }
            transition.video.presentReplayPicture(checkpoint.picture)
        }
        restorePresentation(checkpoint)
        reset()
    }

    private func startIsolatedPlayback(_ playback: PreparedPlayback, configuration: DSInputReplayCore,
                                       transition: CoreTransition) async throws {
        // Unloading the live core flushes firmware and virtual SD before the profile is copied.
        await transition.closeOutgoingCore()
        let result: DSInputReplayCore.PlaybackStart
        do {
            result = try await configuration.startPlaybackInBackground(playback.initialCore, original: playback.original.core)
        } catch {
            transition.clearGame()
            throw InputReplaySessionIssue.cannotRecoverProgress
        }
        switch result {
        case .isolated(let isolated):
            transition.install(adoptIsolatedCore(isolated), picture: nil, isolated: true)
        case .restoredOriginal(let prepared, let error):
            transition.install(prepared, picture: playback.original.picture, isolated: false)
            throw error
        }
    }

    private func dsConfiguration(paths: MacGameLaunch.DSPaths, game: Game?, cheats: [GameCheat],
                                 transition: CoreTransition) throws -> DSInputReplayCore {
        guard let game else { throw InputReplaySessionIssue.dsGameNotRunning }
        return DSInputReplayCore(game: game, paths: paths, softwareMetal: transition.video.softwareMetalEnabled,
                                 directMetal: transition.video.directMetalEnabled, cheats: cheats,
                                 clip: transition.microphone.replayClipSamples)
    }
}

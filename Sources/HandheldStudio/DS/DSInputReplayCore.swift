import Foundation
import RetroBridge

/// Prepares DS replay cores and owns temporary files before the desktop runtime adopts them.
struct DSInputReplayCore: Sendable {
    struct Prepared: Sendable {
        let session: MacCoreSession
        let directMetal: Bool
    }

    struct Isolated: Sendable {
        let core: Prepared
        let directory: DSReplayDirectory
    }

    enum PlaybackStart: Sendable {
        case isolated(Isolated)
        case restoredOriginal(Prepared, any Error)
    }

    let game: Game
    let paths: MacGameLaunch.DSPaths
    let softwareMetal: Bool
    let directMetal: Bool
    let cheats: [GameCheat]
    let clip: [Int16]

    func startPlaybackInBackground(_ checkpoint: InputReplayCoreCheckpoint, original: InputReplayCoreCheckpoint) async throws -> PlaybackStart {
        do {
            try Task.checkCancellation()
            let isolated = try await Task.detached(priority: .userInitiated) {
                try prepareIsolated(checkpoint, in: DSReplayDirectory())
            }.value
            if Task.isCancelled {
                await isolated.core.session.enqueueClose { isolated.directory.remove() }.waitInBackground()
                throw CancellationError()
            }
            return .isolated(isolated)
        } catch {
            return .restoredOriginal(try await reopenInBackground(original), error)
        }
    }

    func reopenInBackground(_ checkpoint: InputReplayCoreCheckpoint) async throws -> Prepared {
        try await Task.detached(priority: .userInitiated) { try open(checkpoint, isolated: nil) }.value
    }

    static func useDeterministicRecordingClock(in core: OpaquePointer, suspendMetal: Bool) {
        _ = rb_set_ds_host_clock(core, false)
        if suspendMetal { _ = rb_set_opengl_metal_delivery(core, false) }
    }

    static func restoreRecordingOptions(in core: OpaquePointer, hostClock: Bool, resumeMetal: Bool) -> Bool {
        _ = rb_set_ds_host_clock(core, hostClock)
        return resumeMetal && rb_set_opengl_metal_delivery(core, true)
    }

    private func prepareIsolated(_ checkpoint: InputReplayCoreCheckpoint, in directory: DSReplayDirectory) throws -> Isolated {
        do {
            try directory.populate(from: paths.system, saves: paths.saves)
            return Isolated(core: try open(checkpoint, isolated: directory), directory: directory)
        } catch {
            directory.remove()
            throw error
        }
    }

    private func open(_ checkpoint: InputReplayCoreCheckpoint, isolated: DSReplayDirectory?) throws -> Prepared {
        let target = isolated.map {
            MacGameLaunch.DSPaths(core: paths.core, system: $0.system, saves: $0.saves, resolution: paths.resolution,
                                  customDNS: paths.customDNS)
        } ?? paths
        let session = try MacCoreSession.open(screenLayout: .stackedDS, MacGameLaunch.dsCoreLoader(game, paths: target))
        let original = isolated == nil
        do {
            try session.access { core in
                _ = rb_set_ds_host_clock(core, original && game.dsClock == .mac)
                if softwareMetal && target.resolution == .native { rb_enable_software_frame_leases(core) }
                // melonDS installs SRAM on the next frame. Do not execute guest code during restoration.
                guard checkpoint.restore(to: core) else { throw InputReplaySessionIssue.cannotRestoreDSState }
            }
            if session.metadata.supportsCheats { try MacGameLaunch.applyCheats(cheats, to: session) }
            let resumedMetal = original ? try session.access { core in
                let enabled = directMetal && rb_set_opengl_metal_delivery(core, true)
                guard clip.isEmpty || DSMicrophoneController.installClip(clip, in: core) else {
                    throw InputReplaySessionIssue.cannotRestoreDSMicrophone
                }
                return enabled
            } : false
            return Prepared(session: session, directMetal: resumedMetal)
        } catch {
            session.close()
            throw error
        }
    }
}

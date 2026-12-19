import Combine
import CoreGraphics
import Foundation
import StudioCoreSupport

/// Serializes desktop snapshot operations against the live core and its prepared storage profile.
@MainActor
final class MacSnapshotController: ObservableObject {
    struct Profile {
        let locations: SnapshotLocations
        let compatibility: StateCompatibility
        let romID: String
        let alternateROMs: Set<String>
        let allowsBackupSwitch: Bool?
    }

    struct Capture: Sendable {
        let fallback: MacPresentedFrame?
        let visibleOpenGLFrame: MacMetalFrame?
        let readsLiveFrame: Bool

        fileprivate func write(from core: OpaquePointer, to destination: SnapshotStore.Destination,
                               performance: EmulationPerformance?) throws -> SnapshotStore.WrittenPreview {
            let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
            defer { if let start { performance?.record(.snapshot, since: start) } }
            let state = try CoreSessionData.readState(from: core)
            let picture = visibleOpenGLFrame?.copyRaster(from: core)?.image ??
                (readsLiveFrame ? MacCoreSession.copyFrame(from: core)?.image : nil) ??
                fallback?.copy(onCoreThread: core)
            return try destination.write(state: state, picture: picture)
        }
    }

    struct PlaybackHooks {
        let suspend: () -> Void
        let receiveAcceptedFrames: () -> Void
        let clearAudio: () -> Void
    }

    private struct Operation {
        let id = UUID()
        let session: MacCoreSession
    }

    @Published private(set) var operationID: UUID?
    private let lifecycle: MacSessionLifecycle
    private var profile: Profile?

    init(lifecycle: MacSessionLifecycle) {
        self.lifecycle = lifecycle
    }

    func setGame(_ profile: Profile) { self.profile = profile }

    func endGame() {
        profile = nil
        operationID = nil
    }

    func requireIdle() throws {
        guard operationID == nil else { throw StudioError("正在处理即时存档，请稍候。") }
    }

    func save(slot: Int, capture: Capture, performance: EmulationPerformance?, playback: PlaybackHooks,
              didSave: (SnapshotStore.WrittenPreview) -> Void) async throws {
        guard let session = lifecycle.session, let profile else { throw SoftwareEmulationError.saveUnsupported }
        try Task.checkCancellation()
        let destination = SnapshotStore.Destination(location: profile.locations.url(for: slot, alternateThreeDSBackup: false),
            coreID: profile.compatibility.buildID, romID: profile.romID,
            allowsThreeDSBackupSwitch: profile.allowsBackupSwitch, coreStateFormat: profile.compatibility.stateFormat)
        let operation = try begin(in: session, suspend: playback.suspend)
        defer { finish(operation, playback: playback) }
        do {
            let preview = try await session.command { try capture.write(from: $0, to: destination, performance: performance) }
            try check(operation)
            didSave(preview)
        } catch {
            try check(operation)
            throw error
        }
    }

    func load(slot: Int, alternateThreeDSBackup: Bool, performance: EmulationPerformance?, playback: PlaybackHooks,
              beforeRestore: () -> Void, didLoad: (CPUFrame?) -> Void) async throws {
        guard let session = lifecycle.session, let profile else { throw SnapshotRequestIssue.loadUnsupported }
        try Task.checkCancellation()
        let accepted: Set<String> = alternateThreeDSBackup ? profile.alternateROMs : [profile.romID]
        guard !accepted.isEmpty else { throw SnapshotRequestIssue.alternateBackupUnavailable }
        let store = SnapshotStore(compatibility: profile.compatibility, acceptedROMs: accepted,
                                  alternateThreeDSBackup: alternateThreeDSBackup)
        let location = profile.locations.url(for: slot, alternateThreeDSBackup: alternateThreeDSBackup)
        let operation = try begin(in: session, suspend: playback.suspend)
        defer { finish(operation, playback: playback) }
        do {
            let layout = session.screenLayout
            let snapshot = try await Task.detached(priority: .userInitiated) {
                let loaded = try store.prepareLoad(from: location)
                return (bytes: loaded.bytes, picture: loaded.picture.map { CPUFrame($0, layout: layout) })
            }.value
            try check(operation)
            try Task.checkCancellation()
            beforeRestore()
            let restored = try await session.command { core in
                let restore = { CoreSessionData.restoreState(snapshot.bytes, to: core) }
                return performance?.measure(.snapshot, restore) ?? restore()
            }
            try check(operation)
            guard restored else { throw SoftwareEmulationError.loadFailed }
            didLoad(snapshot.picture)
        } catch {
            try check(operation)
            throw error
        }
    }

    private func begin(in session: MacCoreSession, suspend: () -> Void) throws -> Operation {
        try requireIdle()
        let operation = Operation(session: session)
        operationID = operation.id
        suspend()
        return operation
    }

    private func check(_ operation: Operation) throws {
        guard operationID == operation.id, lifecycle.session === operation.session else { throw CancellationError() }
    }

    private func finish(_ operation: Operation, playback: PlaybackHooks) {
        guard operationID == operation.id else { return }
        let sessionIsCurrent = lifecycle.session === operation.session
        // Accepted frames still need delivery to the encoder. Keep the reservation
        // during delivery so an older frame cannot replace the restored preview.
        if sessionIsCurrent { playback.receiveAcceptedFrames() }
        operationID = nil
        if sessionIsCurrent { playback.clearAudio() }
    }
}

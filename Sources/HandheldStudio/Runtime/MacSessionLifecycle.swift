import Combine
import CoreGraphics
import Foundation
import ModernPlatforms
import StudioCoreSupport

/// Owns the live native session, its save access, and admission to an exclusive operation.
@MainActor
final class MacSessionLifecycle: ObservableObject {
    enum Phase: Equatable {
        case idle, opening(UUID), retiringForLaunch(UUID), closing(UUID), coreOperation(UUID)

        var id: UUID? {
            switch self {
            case .idle: nil
            case .opening(let id), .retiringForLaunch(let id), .closing(let id), .coreOperation(let id): id
            }
        }
    }

    struct Retirement {
        let replay: InputReplaySession
        let performance: EmulationPerformance?
        let quiesce: () -> Void
        let receiveAcceptedFrames: () -> Void
        let recordingPicture: () -> CGImage?
        let clearPresentation: () -> (@Sendable () -> Void)?
    }

    @Published private(set) var phase = Phase.idle
    private(set) var session: MacCoreSession?
    private(set) var saveProfileAccess: [SaveProfileAccess] = []
    var cartridgeSaves = MacBatterySession()
    private var pendingClose: MacCoreSession.CloseCompletion?
    private var invalidatedOperation: UUID?

    var isOpening: Bool {
        switch phase {
        case .opening, .retiringForLaunch: true
        default: false
        }
    }

    var isRetiring: Bool {
        switch phase {
        case .closing, .retiringForLaunch: true
        default: false
        }
    }

    var coreOperationID: UUID? {
        if case .coreOperation(let id) = phase { return id }
        return nil
    }

    func requireIdle() throws {
        guard phase == .idle else { throw StudioError("正在切换游戏，请稍候。") }
    }

    func openInBackground(_ launch: MacGameLaunch, presentation: ThreeDSPresentationPreference, retirement: Retirement,
                          requireSnapshotIdle: () throws -> Void,
                          publish: (MacGameLaunch.Selection, MacGameLaunch.Prepared) -> Void) async throws {
        try requireIdle()
        try Task.checkCancellation()
        try requireLaunchAllowed(launch.game)
        try requireSnapshotIdle()
        let operation = UUID()
        phase = .opening(operation)
        defer { finish(operation) }

        let selection = try await Task.detached(priority: .userInitiated) { try launch.preflight() }.value
        try check(operation)
        try requireSnapshotIdle()
        try requireLaunchAllowed(launch.game)
        if let outgoing = session {
            phase = .retiringForLaunch(operation)
            try await retire(outgoing, operation: operation, using: retirement)
            try check(operation)
            phase = .opening(operation)
        }
        try requireLaunchAllowed(launch.game)
        let prepared = try await Task.detached(priority: .userInitiated) {
            try Self.prepare(launch, selection: selection, presentation: presentation)
        }.value
        do {
            try check(operation)
            try requireLaunchAllowed(launch.game)
        } catch {
            await closeDetached(prepared.session, holding: prepared.access)
            throw error
        }
        publish(selection, prepared)
    }

    func closeInBackground(requireSnapshotIdle: () throws -> Void, retirement: Retirement) async throws {
        try requireIdle()
        try Task.checkCancellation()
        try requireSnapshotIdle()
        guard let outgoing = session else { return }
        let operation = UUID()
        phase = .closing(operation)
        defer { finish(operation) }
        try await retire(outgoing, operation: operation, using: retirement)
        try check(operation)
    }

    func install(_ prepared: MacGameLaunch.Prepared) {
        installReplacementCore(prepared.session)
        saveProfileAccess = prepared.access
        cartridgeSaves = prepared.cartridgeSaves
    }

    /// An isolated DS replay exchanges the native core without releasing the live save access.
    func installReplacementCore(_ replacement: MacCoreSession) {
        precondition(session == nil)
        session = replacement
    }

    func detachCore(closing: Bool) {
        if closing { session?.close() }
        session = nil
    }

    func clearSaveOwnership() {
        precondition(session == nil)
        saveProfileAccess.removeAll()
        cartridgeSaves = MacBatterySession()
    }

    func closeDetached(_ outgoing: MacCoreSession, removing directory: DSReplayDirectory? = nil,
                       holding access: [SaveProfileAccess] = [], writeReport: (@Sendable () -> Void)? = nil) async {
        precondition(session !== outgoing && pendingClose == nil)
        let completion = outgoing.enqueueClose { directory?.remove() }
        pendingClose = completion
        await completion.waitInBackground()
        pendingClose = nil
        withExtendedLifetime(access) {}
        if let writeReport {
            await Task.detached(priority: .utility) { writeReport() }.value
        }
    }

    func beginCoreOperation() throws -> UUID {
        try requireIdle()
        let operation = UUID()
        phase = .coreOperation(operation)
        return operation
    }

    func checkCoreOperation(_ operation: UUID, in session: MacCoreSession) throws {
        guard coreOperationID == operation, self.session === session else { throw CancellationError() }
    }

    func flushBattery(in session: MacCoreSession, operation: UUID, performance: EmulationPerformance?) async throws {
        let plan = cartridgeSaves.plan
        let outcome = try await session.command { plan.write(from: $0, performance: performance) }
        try checkCoreOperation(operation, in: session)
        try cartridgeSaves.acceptFlush(outcome)
    }

    @discardableResult
    func finishCoreOperation(_ operation: UUID) -> Bool {
        guard coreOperationID == operation else { return false }
        finish(operation)
        return true
    }

    func invalidateGameOperationAndWaitForNativeClose() {
        invalidatedOperation = phase.id
        pendingClose?.wait()
    }

    private func retire(_ outgoing: MacCoreSession, operation: UUID, using retirement: Retirement) async throws {
        retirement.quiesce()
        // Drain accepted frames and checkpoints before using their latest write as the flush baseline.
        try await outgoing.command { _ in () }
        try check(operation)
        retirement.receiveAcceptedFrames()
        // Replay playback already flushed the live cartridge before mounting the isolated progress.
        if !retirement.replay.mode.isPlayback {
            let plan = cartridgeSaves.plan
            let performance = retirement.performance
            let outcome = try await outgoing.command { plan.write(from: $0, performance: performance) }
            try requireCurrent(operation)
            try cartridgeSaves.acceptFlush(outcome)
            try check(operation)
            if retirement.replay.mode == .recording {
                _ = try await retirement.replay.exportRecordingInBackground(in: outgoing, lastFrame: retirement.recordingPicture())
                // An exported recording has committed. Finish closing even if a replacement launch was canceled.
                try requireCurrent(operation)
                guard session === outgoing else { throw CancellationError() }
            }
        }
        let access = saveProfileAccess
        let directory = retirement.replay.takeIsolatedDirectory()
        let writeReport = retirement.clearPresentation()
        // melonDS can write firmware or SD data into the isolated directory during native unload.
        await closeDetached(outgoing, removing: directory, holding: access, writeReport: writeReport)
    }

    private func requireCurrent(_ operation: UUID) throws {
        guard phase.id == operation, invalidatedOperation != operation else { throw CancellationError() }
    }

    private func check(_ operation: UUID) throws {
        try requireCurrent(operation)
        try Task.checkCancellation()
    }

    private func finish(_ operation: UUID) {
        guard phase.id == operation else { return }
        invalidatedOperation = nil
        phase = .idle
    }

    private func requireLaunchAllowed(_ game: Game) throws {
        if game.platform == .threeDS, ModernLauncher.azaharUpdateInProgress {
            throw ModernLaunchError.azaharUpdateInProgress
        }
    }

    private nonisolated static func prepare(_ launch: MacGameLaunch, selection: MacGameLaunch.Selection,
                                           presentation: ThreeDSPresentationPreference) throws -> MacGameLaunch.Prepared {
        let sharedMetal = presentation.allowsSharedMetal(useVulkan: launch.game.platform == .threeDS,
            scale: selection.requestedThreeDSResolution.rawValue, pipelineAvailable: true)
        return try launch.prepare(selection, allowSharedMetal: sharedMetal, allowMetal: presentation == .automatic)
    }
}

import Foundation
import StudioCoreSupport

/// Reads and commits cartridge saves while an exclusive desktop operation owns the native session.
@MainActor
struct MacCartridgeSaveExchange {
    struct Import {
        let source: MacCartridgeSaveImport
        let target: URL
        let previousMemory: Data
    }

    struct ResetResult {
        let cheatError: String?
        let requiresRestart: Bool
    }

    let lifecycle: MacSessionLifecycle
    let session: MacCoreSession
    let operationID: UUID

    func export(to url: URL, playerMemoryID: UInt32, includesMBC3: Bool) async throws {
        let checkpoint = lifecycle.cartridgeSaves.plan
        let output = try await session.command {
            try MacCartridgeSaveExport.capture(in: $0, id: playerMemoryID, includesMBC3: includesMBC3,
                                               checkpoint: checkpoint)
        }
        try checkSession()
        try Task.checkCancellation()
        let activeTargets = lifecycle.cartridgeSaves.targets
        try await Task.detached(priority: .userInitiated) {
            try output.write(to: url, activeTargets: activeTargets, playerMemoryID: playerMemoryID)
        }.value
    }

    func prepareImport(from url: URL, platform: Platform, supportsMBC3: Bool,
                       performance: EmulationPerformance?) async throws -> Import {
        guard let target = lifecycle.cartridgeSaves.targets.first(where: { $0.id == 0 })?.url,
              let previous = try await session.command({ CoreSessionData.readMemory(0, from: $0) }) else {
            throw MacCartridgeSaveError.noImportableSave
        }
        let source = try await Task.detached(priority: .userInitiated) {
            try MacCartridgeSaveImport.read(from: url, platform: platform, memorySize: previous.count, supportsMBC3: supportsMBC3)
        }.value
        try checkSession()
        try Task.checkCancellation()
        try await lifecycle.flushBattery(in: session, operation: operationID, performance: performance)
        try Task.checkCancellation()
        return Import(source: source, target: target, previousMemory: previous)
    }

    func install(_ cartridge: MacCartridgeSaveImport.Cartridge, from prepared: Import,
                 prepareReset: () -> [GameCheat]?) async throws -> ResetResult {
        let checkpoint = lifecycle.cartridgeSaves.plan
        let preserveIncompatibleSave = lifecycle.cartridgeSaves.incompatible.contains(0)
        let target = prepared.target
        let previous = prepared.previousMemory
        do {
            try await session.command {
                try cartridge.install(in: $0, target: target, previousMemory: previous, checkpoint: checkpoint,
                                      preserveIncompatibleSave: preserveIncompatibleSave)
            }
        } catch let failure as MacCartridgeSaveImport.RecoveryRequired {
            try checkSession()
            if !failure.restoredMemory { lifecycle.cartridgeSaves.incompatible.insert(0) }
            throw failure
        }
        try checkSession()
        lifecycle.cartridgeSaves.incompatible.remove(0)
        lifecycle.cartridgeSaves.lastWritten[0] = cartridge.stored
        let cheats = prepareReset()
        let clock = cartridge.resetsGBAClock ? ClassicBattery.gbaClock(in: cartridge.stored) : nil
        let reset = try await session.command { core -> (cheatError: String?, gbaClockLoaded: Bool, reseeded: Bool) in
            let error = MacCoreSession.resetGuest(core, cheats: cheats)
            let clockLoaded = cartridge.resetsGBAClock &&
                BatterySaveStore.restoreGBAClock(clock, id: 0, into: core, resetMissing: true)
            // melonDS copies outgoing cartridge RAM back to its frontend buffer during reset.
            let reseeded = !cartridge.reseedsDSMemory || CoreSessionData.writeMemory(cartridge.memory, id: 0, to: core)
            return (error, clockLoaded, reseeded)
        }
        try checkSession()
        if cartridge.resetsGBAClock {
            lifecycle.cartridgeSaves.rememberGBAClock(clock, id: 0, loaded: reset.gbaClockLoaded)
        }
        if !reset.reseeded { lifecycle.cartridgeSaves.incompatible.insert(0) }
        return ResetResult(cheatError: reset.cheatError, requiresRestart: !reset.reseeded)
    }

    func reopenGameBoy(with battery: Data, clock: Data?, target: URL, game: Game, paths: StudioPaths, allowMetal: Bool,
                       retirePresentation: () -> (@Sendable () -> Void)?,
                       publish: (MacGameLaunch, MacGameLaunch.Selection, MacGameLaunch.Prepared, _ imported: Bool) -> Void) async throws {
        guard let clockTarget = lifecycle.cartridgeSaves.targets.first(where: { $0.id == 1 })?.url,
              let lock = lifecycle.saveProfileAccess.first else {
            throw MacCartridgeSaveError.cannotAccessGameBoyClock
        }
        let launch = MacGameLaunch(game: game, paths: paths, link: nil, printer: false,
                                   dsLink: nil, pocketWalker: nil, retainedGBSaveLock: lock)
        let selection = try await Task.detached(priority: .userInitiated) { try launch.preflight() }.value
        try checkSession()
        try Task.checkCancellation()
        let transaction = GameBoyBatteryImport(battery: target, clock: clockTarget)
        do {
            let prepared = try await transaction.replace(battery: battery, clock: clock) {
                // mGBA must see the paired SRAM and RTC files before its first guest frame.
                let writeReport = retirePresentation()
                await lifecycle.closeDetached(session, holding: [lock], writeReport: writeReport)
                return try await Self.prepareGameBoyCore(launch, selection: selection, allowMetal: allowMetal)
            }
            publish(launch, selection, prepared, true)
        } catch let failure as GameBoyBatteryImport.RecoveryRequired {
            if lifecycle.session === session {
                let writeReport = retirePresentation()
                await lifecycle.closeDetached(session, holding: [lock], writeReport: writeReport)
            }
            throw failure
        } catch {
            if lifecycle.session == nil,
               let prepared = try? await Self.prepareGameBoyCore(launch, selection: selection, allowMetal: allowMetal) {
                publish(launch, selection, prepared, false)
            }
            throw error
        }
    }

    private func checkSession() throws {
        try lifecycle.checkCoreOperation(operationID, in: session)
    }

    private nonisolated static func prepareGameBoyCore(_ launch: MacGameLaunch, selection: MacGameLaunch.Selection,
                                                       allowMetal: Bool) async throws -> MacGameLaunch.Prepared {
        try await Task.detached(priority: .userInitiated) {
            let prepared = try launch.prepare(selection, allowSharedMetal: false, allowMetal: allowMetal)
            if let failure = prepared.bootFrame.failure {
                prepared.session.close()
                throw StudioError(failure)
            }
            return prepared
        }.value
    }
}

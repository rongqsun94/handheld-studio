import Foundation
import StudioCoreSupport

struct GameBoyBatteryImport: Sendable {
    struct RecoveryRequired: Error {
        let cause: (any Error)?
        let rollbackError: any Error
    }

    let battery: URL
    let clock: URL

    private var folder: URL { battery.deletingLastPathComponent() }
    private var backup: URL { folder.appending(path: "Before import.sav") }
    private var clockBackup: URL { folder.appending(path: "Before import.rtc") }
    private var pending: URL { folder.appending(path: ".mbc3-import.json") }

    private struct SavedFiles: Codable {
        let battery: Data?
        let clock: Data?
        let backup: Data?
        let clockBackup: Data?
    }

    static func recover(for game: Game, paths: StudioPaths) throws {
        try GameBoyBatteryImport(battery: paths.classicBatteryURL(game), clock: paths.classicClockURL(game))
            .recoverInterruptedImport()
        if game.classicSaveProfile != nil {
            var original = game
            original.classicSaveProfile = nil
            try GameBoyBatteryImport(battery: paths.classicBatteryURL(original), clock: paths.classicClockURL(original))
                .recoverInterruptedImport()
        }
    }

    func replace<Prepared: Sendable>(battery newBattery: Data, clock newClock: Data?,
                                      reopen: @MainActor () async throws -> Prepared) async throws -> Prepared {
        let journal = try await Task.detached(priority: .userInitiated) {
            try stage(battery: newBattery, clock: newClock)
        }.value
        do { return try await reopen() }
        catch {
            let cause = error
            try await Task.detached(priority: .userInitiated) { try rollBack(after: cause, committedJournal: journal) }.value
            throw cause
        }
    }

    private func stage(battery newBattery: Data, clock newClock: Data?) throws -> Data {
        do { try recoverInterruptedImport() }
        catch { throw RecoveryRequired(cause: nil, rollbackError: error) }
        let saved = SavedFiles(battery: try Self.read(battery), clock: try Self.read(clock),
                               backup: try Self.read(backup), clockBackup: try Self.read(clockBackup))
        let journal = try JSONEncoder().encode(saved)
        try journal.write(to: pending, options: .atomic)
        do {
            try Self.update(saved.battery, at: backup)
            try Self.update(saved.clock, at: clockBackup)
            try Self.update(newBattery, at: battery)
            try Self.update(newClock ?? saved.clock, at: clock)
            try FileManager.default.removeItem(at: pending)
            return journal
        } catch {
            let cause = error
            try rollBack(after: cause)
            throw cause
        }
    }

    private func rollBack(after cause: any Error, committedJournal: Data? = nil) throws {
        do {
            if let committedJournal { try committedJournal.write(to: pending, options: .atomic) }
            try recoverInterruptedImport()
        } catch {
            throw RecoveryRequired(cause: cause, rollbackError: error)
        }
    }

    func recoverInterruptedImport() throws {
        // The journal already holds both original files. A restart before commit restores
        // the pair under the same save lock before the emulator sees either file.
        guard let journal = try Self.read(pending, maximum: 6 * 1024 * 1024) else { return }
        let saved = try JSONDecoder().decode(SavedFiles.self, from: journal)
        try Self.update(saved.battery, at: battery)
        try Self.update(saved.clock, at: clock)
        try Self.update(saved.backup, at: backup)
        try Self.update(saved.clockBackup, at: clockBackup)
        try FileManager.default.removeItem(at: pending)
    }

    private static func read(_ path: URL, maximum: Int = 1024 * 1024) throws -> Data? {
        do { return try CartridgeSaveFile.readIfPresent(path, allowedByteCount: { $0 <= maximum }) }
        catch CartridgeSaveFile.Issue.invalidFile, CartridgeSaveFile.Issue.invalidLength {
            throw MacCartridgeSaveError.unreadableSavedFile(name: path.lastPathComponent)
        } catch CartridgeSaveFile.Issue.changed {
            throw MacCartridgeSaveError.savedFileChanged
        }
    }

    private static func update(_ data: Data?, at path: URL) throws {
        guard try read(path) != data else { return }
        if let data {
            try data.write(to: path, options: .atomic)
        } else {
            try FileManager.default.removeItem(at: path)
        }
    }
}

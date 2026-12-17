import Foundation

struct GameBoyBatteryImport {
    struct RecoveryRequired: LocalizedError {
        var errorDescription: String? { "无法恢复导入前的卡带存档和时钟。请保留导入前的备份文件。" }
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

    func replace(battery newBattery: Data, clock newClock: Data?, reopen: () throws -> Void) throws {
        try recoverInterruptedImport()
        let saved = SavedFiles(battery: try Self.read(battery), clock: try Self.read(clock),
                               backup: try Self.read(backup), clockBackup: try Self.read(clockBackup))
        let journal = try JSONEncoder().encode(saved)
        try journal.write(to: pending, options: .atomic)
        var committed = false
        do {
            try Self.update(saved.battery, at: backup)
            try Self.update(saved.clock, at: clockBackup)
            try Self.update(newBattery, at: battery)
            try Self.update(newClock ?? saved.clock, at: clock)
            try FileManager.default.removeItem(at: pending)
            committed = true
            try reopen()
        } catch {
            do {
                if committed { try journal.write(to: pending, options: .atomic) }
                try recoverInterruptedImport()
            } catch {
                throw RecoveryRequired()
            }
            throw error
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
        do {
            let attributes = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  let size = attributes.fileSize, (0...maximum).contains(size) else {
                throw StudioError("无法读取存档「\(path.lastPathComponent)」。")
            }
            let data = try Data(contentsOf: path)
            guard data.count == size else { throw StudioError("存档在导入期间发生变化。") }
            return data
        } catch CocoaError.fileReadNoSuchFile {
            return nil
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

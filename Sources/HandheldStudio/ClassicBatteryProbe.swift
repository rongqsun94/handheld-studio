import Foundation
import RetroBridge
import StudioCoreSupport

enum ClassicBatteryProbe {
    static func size(for game: Game, paths: StudioPaths) throws -> Int {
        guard game.platform.cable != nil, let name = game.platform.core else {
            throw StudioError("请先结束游戏，再采用联机存档。")
        }
        let enhanced = paths.enhancedCore(for: game.platform.romPlatform)
        let core = if EReaderCartridge.isReader(game) {
            try EReaderCartridge.soloCore(in: paths, enhanced: enhanced)
        } else {
            try enhanced ?? paths.core(name)
        }
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appending(path: "Handheld Save Check \(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }

        let model = game.gameBoyModel
        let corePath = core.path, rom = game.url.path, system = paths.system.path, saves = scratch.path
        let option = model.coreOption, border = model == .superGameBoy
        do {
            // Keep the temporary native session within one worker command, including teardown.
            let size = try EmulationThread.shared.sync {
                Result {
                    let probe = try MacCoreSession.open { error in
                        if let option {
                            return rb_create_game_boy(corePath, rom, system, saves, option, border, &error, error.count)
                        }
                        return rb_create(corePath, rom, system, saves, &error, error.count)
                    }
                    defer { probe.close() }
                    return probe.access { rb_memory_size($0, 0) }
                }
            }.get()
            guard size > 0 else { throw StudioError("「\(game.title)」没有可采用的卡带存档。") }
            return size
        } catch let error as MacCoreSession.OpenError {
            throw StudioError("无法检查「\(game.title)」的卡带存档。\(error.diagnostic)")
        }
    }
}

import Foundation

extension RuntimeAlerts {
    static func message(for error: MacLaunchError) -> String {
        switch error {
        case .printerRequiresGameBoy:
            return String(localized: "runtime.macLaunch.printerRequiresGameBoy",
                          defaultValue: "请选择一款 Game Boy 或 Game Boy Color 游戏连接打印机。", table: "RuntimeAlerts")
        case .unsupportedGameBoyModel:
            return String(localized: "runtime.macLaunch.unsupportedGameBoyModel",
                          defaultValue: "这张卡带不支持所选的 Game Boy 主机模式。请在游戏库选择自动模式。", table: "RuntimeAlerts")
        case .incompatibleLinkCable:
            return String(localized: "runtime.macLaunch.incompatibleLinkCable",
                          defaultValue: "请选择支持同一种联机线的两款游戏。", table: "RuntimeAlerts")
        case .infraredRequiresGameBoyColor:
            return String(localized: "runtime.macLaunch.infraredRequiresGameBoyColor",
                          defaultValue: "请选择两款 Game Boy Color 游戏使用红外联机。", table: "RuntimeAlerts")
        case .wirelessRequiresGameBoyAdvance:
            return String(localized: "runtime.macLaunch.wirelessRequiresGameBoyAdvance",
                          defaultValue: "请选择两款 Game Boy Advance 游戏使用无线适配器。", table: "RuntimeAlerts")
        case .invalidEReaderOpponent:
            return String(localized: "runtime.macLaunch.invalidEReaderOpponent",
                          defaultValue: "请选择一台支持联机线的 e-Reader 作为玩家 2。", table: "RuntimeAlerts")
        case .requiresJapaneseEReader:
            return String(localized: "runtime.macLaunch.requiresJapaneseEReader",
                          defaultValue: "这款日版宝可梦需要日版 Card e-Reader+ 联机。", table: "RuntimeAlerts")
        case .requiresExternalEmulator:
            return String(localized: "runtime.macLaunch.requiresExternalEmulator",
                          defaultValue: "该平台需要外部模拟器。", table: "RuntimeAlerts")
        case .missingCore(let name):
            return String(localized: "runtime.macLaunch.missingCore",
                          defaultValue: "缺少模拟核心「\(name)」。请下载完整版 Handheld Studio 并重新安装。", table: "RuntimeAlerts")
        case .missingDSAccessoryCore:
            return String(localized: "runtime.macLaunch.missingDSAccessoryCore",
                          defaultValue: "当前安装缺少支持所选 DS 模式的 melonDS 内核。请下载完整版 Handheld Studio 并重新安装。",
                          table: "RuntimeAlerts")
        case .unsupportedEReaderCore:
            return String(localized: "runtime.macLaunch.unsupportedEReaderCore",
                          defaultValue: "当前联机内核无法启动这台 e-Reader。", table: "RuntimeAlerts")
        case .installedThreeDSProgramMismatch:
            return String(localized: "runtime.macLaunch.installedThreeDSProgramMismatch",
                          defaultValue: "已安装的 3DS 程序校验失败。原有游戏进度已保留。", table: "RuntimeAlerts")
        case .pocketWalkerConnectionFailed:
            return String(localized: "runtime.macLaunch.pocketWalkerConnectionFailed",
                          defaultValue: "无法建立卡带与 Pokéwalker 的红外连接。", table: "RuntimeAlerts")
        }
    }
}

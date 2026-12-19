import Foundation

extension RuntimeAlerts {
    static var dsiIncompleteCartridgeNote: String {
        String(localized: "runtime.dsi.incompleteCartridgeNote",
               defaultValue: "卡带的 DSi 程序不完整。请用完整备份重新导入此游戏。", table: "RuntimeAlerts")
    }
}

extension DSiGameProfile.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .cartridgeChangedDuringCopy:
            return String(localized: "runtime.dsi.cartridgeChangedDuringCopy",
                          defaultValue: "复制过程中卡带文件发生变更。请重新打开 DSi 模式。", table: "RuntimeAlerts")
        case .incompleteCartridge:
            return String(localized: "runtime.dsi.incompleteCartridge",
                          defaultValue: "这份卡带缺少完整的 DSi 程序。请选择含 DSi 区域的完整卡带备份。", table: "RuntimeAlerts")
        case .missingDSiSave:
            return String(localized: "runtime.dsi.missingSave",
                          defaultValue: "这个游戏还没有 DSi 存档。", table: "RuntimeAlerts")
        case .saveSizeMismatch:
            return String(localized: "runtime.dsi.saveSizeMismatch",
                          defaultValue: "DSi 存档的大小与当前 DS 进度不匹配。", table: "RuntimeAlerts")
        case .saveChanged:
            return String(localized: "runtime.dsi.saveChanged",
                          defaultValue: "DS 存档正在变更。请退出游戏后重试。", table: "RuntimeAlerts")
        case .invalidSave:
            return String(localized: "runtime.dsi.invalidSave",
                          defaultValue: "无法读取 DS 存档。请选择游戏生成的有效存档。", table: "RuntimeAlerts")
        }
    }
}

extension DSiCompanion.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .notBundled:
            return String(localized: "runtime.dsi.companionNotBundled",
                          defaultValue: "请使用包含 melonDS DSi 的打包版 Handheld Studio。", table: "RuntimeAlerts")
        case .unsupportedMacOS(let minimum):
            return String(localized: "runtime.dsi.unsupportedMacOS",
                          defaultValue: "随附的 melonDS DSi 需要 macOS \(minimum) 或更新版本。", table: "RuntimeAlerts")
        }
    }
}

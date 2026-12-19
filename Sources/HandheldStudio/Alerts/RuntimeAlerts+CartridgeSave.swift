import Foundation

extension RuntimeAlerts {
    static func cartridgeSaveImported() -> String {
        String(localized: "runtime.cartridgeSave.imported", defaultValue: "已导入存档，旧存档已备份。", table: "RuntimeAlerts")
    }

    static func gameBoySaveImported(includesClock: Bool) -> String {
        if includesClock {
            return String(localized: "runtime.cartridgeSave.gameBoyImportedWithClock",
                          defaultValue: "已导入存档和卡带时钟，旧存档与时钟已备份。", table: "RuntimeAlerts")
        }
        return String(localized: "runtime.cartridgeSave.gameBoyImported",
                      defaultValue: "已导入存档，旧存档与时钟已备份。", table: "RuntimeAlerts")
    }
}

extension MacCartridgeSaveError: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidSourceFile:
            return String(localized: "runtime.cartridgeSave.invalidSourceFile",
                          defaultValue: "请选择有效的卡带存档。", table: "RuntimeAlerts")
        case .sizeMismatch:
            return String(localized: "runtime.cartridgeSave.sizeMismatch",
                          defaultValue: "存档大小与当前游戏不匹配。", table: "RuntimeAlerts")
        case .sourceSizeChanged:
            return String(localized: "runtime.cartridgeSave.sourceSizeChanged",
                          defaultValue: "存档文件大小已变更，请重新选择。", table: "RuntimeAlerts")
        case .invalidGameBoyClock:
            return String(localized: "runtime.cartridgeSave.invalidGameBoyClock",
                          defaultValue: "无法读取这个存档中的 Game Boy 卡带时钟。", table: "RuntimeAlerts")
        case .writeMemoryFailed:
            return String(localized: "runtime.cartridgeSave.writeMemoryFailed",
                          defaultValue: "无法导入这个存档。", table: "RuntimeAlerts")
        case .noImportableSave:
            return String(localized: "runtime.cartridgeSave.noImportableSave",
                          defaultValue: "当前游戏没有可导入的卡带存档。", table: "RuntimeAlerts")
        case .noExportableSave:
            return String(localized: "runtime.cartridgeSave.noExportableSave",
                          defaultValue: "当前游戏没有可导出的游戏内存档。", table: "RuntimeAlerts")
        case .cannotAccessGameBoyClock:
            return String(localized: "runtime.cartridgeSave.cannotAccessGameBoyClock",
                          defaultValue: "无法访问 Game Boy 卡带时钟。", table: "RuntimeAlerts")
        case .cannotExportGameBoyClock:
            return String(localized: "runtime.cartridgeSave.cannotExportGameBoyClock",
                          defaultValue: "无法导出 Game Boy 卡带时钟。", table: "RuntimeAlerts")
        case .clockedExportOverwritesActiveSave:
            return String(localized: "runtime.cartridgeSave.clockedExportOverwritesActiveSave",
                          defaultValue: "请将带卡带时钟的存档导出到另一个位置。", table: "RuntimeAlerts")
        case .exportOverwritesOtherActiveSave(let name):
            return String(localized: "runtime.cartridgeSave.exportOverwritesOtherActiveSave",
                          defaultValue: "「\(name)」是当前会话的另一份存档或时钟文件。请选择其他导出位置。",
                          table: "RuntimeAlerts")
        case .restartToReadImportedSave:
            return String(localized: "runtime.cartridgeSave.restartToReadImportedSave",
                          defaultValue: "存档已写入。请退出并重新启动游戏以读取新存档。", table: "RuntimeAlerts")
        case .unreadableSavedFile(let name):
            return String(localized: "runtime.cartridgeSave.unreadableSavedFile",
                          defaultValue: "无法读取存档「\(name)」。", table: "RuntimeAlerts")
        case .savedFileChanged:
            return String(localized: "runtime.cartridgeSave.savedFileChanged",
                          defaultValue: "存档在导入期间发生变化。", table: "RuntimeAlerts")
        case .unsupportedDSFormatOrSize:
            return String(localized: "runtime.cartridgeSave.unsupportedDSFormatOrSize",
                          defaultValue: "DS 存档格式或大小与当前游戏不匹配。", table: "RuntimeAlerts")
        case .noCashIncomplete:
            return String(localized: "runtime.cartridgeSave.noCashIncomplete",
                          defaultValue: "NO$GBA 存档的文件头或数据不完整。", table: "RuntimeAlerts")
        case .noCashUnsupportedCompression:
            return String(localized: "runtime.cartridgeSave.noCashUnsupportedCompression",
                          defaultValue: "此 NO$GBA 存档的压缩方式暂不支持。请用原模拟器另存为 Raw 格式。", table: "RuntimeAlerts")
        case .noCashExceedsCapacity:
            return String(localized: "runtime.cartridgeSave.noCashExceedsCapacity",
                          defaultValue: "NO$GBA 存档超出此卡带的存储容量，超出部分仍有数据。", table: "RuntimeAlerts")
        case .deSmuMEIncompleteFooter:
            return String(localized: "runtime.cartridgeSave.deSmuMEIncompleteFooter",
                          defaultValue: "DeSmuME 存档缺少完整的文件尾。", table: "RuntimeAlerts")
        case .deSmuMEUnsupportedVersion:
            return String(localized: "runtime.cartridgeSave.deSmuMEUnsupportedVersion",
                          defaultValue: "暂不支持此 DeSmuME 存档文件版本。", table: "RuntimeAlerts")
        case .deSmuMEInvalidRecordedSize:
            return String(localized: "runtime.cartridgeSave.deSmuMEInvalidRecordedSize",
                          defaultValue: "DeSmuME 存档记录的文件大小无效。", table: "RuntimeAlerts")
        case .deSmuMEFooterPositionMismatch:
            return String(localized: "runtime.cartridgeSave.deSmuMEFooterPositionMismatch",
                          defaultValue: "DeSmuME 存档的文件尾位置与记录不符。", table: "RuntimeAlerts")
        case .deSmuMEExceedsCapacity:
            return String(localized: "runtime.cartridgeSave.deSmuMEExceedsCapacity",
                          defaultValue: "DeSmuME 存档含有超出当前卡带容量的数据。", table: "RuntimeAlerts")
        }
    }
}

extension GameBoyBatteryImport.RecoveryRequired: LocalizableStudioError {
    var alertMessage: String {
        let heading = String(localized: "runtime.cartridgeSave.gameBoyRecoveryRequired",
                             defaultValue: "无法恢复导入前的卡带存档和时钟。请保留导入前的备份文件。", table: "RuntimeAlerts")
        let details = [heading, cause.map { RuntimeAlerts.message(for: $0) },
                       RuntimeAlerts.message(for: rollbackError)].compactMap { $0 }
        return details.joined(separator: "\n")
    }
}

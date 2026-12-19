import Foundation

extension RuntimeAlerts {
    static func message(for issue: SwitchSaveTransfer.Issue) -> String {
        switch issue {
        case .wirelessLocationChanged:
            String(localized: "runtime.switchSave.wirelessLocationChanged",
                   defaultValue: "联机存档位置已变化。请刷新存档列表。", table: "RuntimeAlerts")
        case .destinationLocationChanged:
            String(localized: "runtime.switchSave.destinationLocationChanged",
                   defaultValue: "目标存档位置已变化。请刷新存档列表。", table: "RuntimeAlerts")
        case .sourceLocationChanged:
            String(localized: "runtime.switchSave.sourceLocationChanged",
                   defaultValue: "来源存档位置已变化。请刷新存档列表。", table: "RuntimeAlerts")
        case .backupUnreadable:
            String(localized: "runtime.switchSave.backupUnreadable",
                   defaultValue: "无法读取所选的存档备份。", table: "RuntimeAlerts")
        case .sameSourceAndDestination:
            String(localized: "runtime.switchSave.sameSourceAndDestination",
                   defaultValue: "请选择不同的来源和目标存档。", table: "RuntimeAlerts")
        case .sourceEmpty:
            String(localized: "runtime.switchSave.sourceEmpty",
                   defaultValue: "来源还没有游戏内存档。", table: "RuntimeAlerts")
        case .edenSizeUnreadable:
            String(localized: "runtime.switchSave.edenSizeUnreadable",
                   defaultValue: "Eden 的存档大小资料无法读取。", table: "RuntimeAlerts")
        case .saveFolderUnreadable:
            String(localized: "runtime.switchSave.saveFolderUnreadable",
                   defaultValue: "无法读取游戏存档文件夹。", table: "RuntimeAlerts")
        case .unsupportedFile:
            String(localized: "runtime.switchSave.unsupportedFile",
                   defaultValue: "存档文件夹中有符号链接或特殊文件。", table: "RuntimeAlerts")
        case .inUse:
            String(localized: "runtime.switchSave.inUse",
                   defaultValue: "这个存档正在使用。请退出模拟器或等另一项复制完成。", table: "RuntimeAlerts")
        }
    }
}

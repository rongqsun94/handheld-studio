import Foundation
import ModernPlatforms

extension RuntimeAlerts {
    static func chooseSwitchApplication(_ engine: ModernEngine) -> String {
        String(localized: "runtime.switchSetup.chooseApplication",
               defaultValue: "请先在侧栏选择 \(engine.name) 应用。", table: "RuntimeAlerts")
    }
}

extension SwitchModShelf.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidTitleID:
            String(localized: "runtime.switchMod.invalidTitleID",
                   defaultValue: "Title ID 应为 16 位十六进制。", table: "RuntimeAlerts")
        case .ambiguousTitleFolder:
            String(localized: "runtime.switchMod.ambiguousTitleFolder",
                   defaultValue: "有多个大小写不同的同一 Title ID 目录。请在 Finder 中合并目录。", table: "RuntimeAlerts")
        case .invalidFolderName:
            String(localized: "runtime.switchMod.invalidFolderName",
                   defaultValue: "请选择有名称的模组文件夹。", table: "RuntimeAlerts")
        case .missingContentFolders:
            String(localized: "runtime.switchMod.missingContentFolders",
                   defaultValue: "请选择直接包含 romfs、exefs 或 cheats 子目录的模组文件夹。", table: "RuntimeAlerts")
        case .sourceInsideModFolder:
            String(localized: "runtime.switchMod.sourceInsideModFolder",
                   defaultValue: "请选择位于模组资料目录之外的来源。", table: "RuntimeAlerts")
        case .locationChanged:
            String(localized: "runtime.switchMod.locationChanged",
                   defaultValue: "模组位置已变更，请重新打开模组列表。", table: "RuntimeAlerts")
        case .linkedContentFolder:
            String(localized: "runtime.switchMod.linkedContentFolder",
                   defaultValue: "模组里有符号链接。请选择解压后的独立文件夹。", table: "RuntimeAlerts")
        case .duplicateContentFolder(let layer):
            String(localized: "runtime.switchMod.duplicateContentFolder",
                   defaultValue: "模组中有多个同名的 \(layer) 子目录。", table: "RuntimeAlerts")
        case .unreadableFolder:
            String(localized: "runtime.switchMod.unreadableFolder",
                   defaultValue: "无法读取模组文件夹。", table: "RuntimeAlerts")
        case .unsupportedFile:
            String(localized: "runtime.switchMod.unsupportedFile",
                   defaultValue: "模组里有符号链接或特殊文件。请选择解压后的独立文件夹。", table: "RuntimeAlerts")
        case .nameInUse(let name):
            String(localized: "runtime.switchMod.nameInUse",
                   defaultValue: "已存在同名模组「\(name)」。请为新模组换一个文件夹名。", table: "RuntimeAlerts")
        case .expectedDirectory:
            String(localized: "runtime.switchMod.expectedDirectory",
                   defaultValue: "模组路径应为文件夹。", table: "RuntimeAlerts")
        }
    }
}

extension RyubingUpdateStore.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .configurationBusy:
            String(localized: "runtime.ryubingUpdate.configurationBusy",
                   defaultValue: "此游戏的更新配置正在保存。", table: "RuntimeAlerts")
        case .configurationChanged:
            String(localized: "runtime.ryubingUpdate.configurationChanged",
                   defaultValue: "Ryubing 的配置已变化。请关闭窗口后重新打开。", table: "RuntimeAlerts")
        case .configurationUnreadable:
            String(localized: "runtime.ryubingUpdate.configurationUnreadable",
                   defaultValue: "Ryubing 的更新配置无法读取。请在模拟器里检查这个游戏的更新设置。", table: "RuntimeAlerts")
        case .selectedPackageUnreadable:
            String(localized: "runtime.ryubingUpdate.selectedPackageUnreadable",
                   defaultValue: "所选更新包当前无法读取。", table: "RuntimeAlerts")
        }
    }
}

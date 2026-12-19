import Foundation
import ModernPlatforms
import ROMCatalog
import StudioCoreSupport

extension RuntimeAlerts {
    static func cheatLoadMessage(for error: any Error) -> String {
        let detail = message(for: error)
        return String(localized: "runtime.cheat.loadFailed",
                      defaultValue: "无法载入作弊码。\(detail)", table: "RuntimeAlerts")
    }

    static func cheatRollbackMessage(for error: any Error) -> String {
        let heading = String(localized: "runtime.cheat.rollbackFailed",
                             defaultValue: "无法恢复之前的金手指。请重新打开游戏。", table: "RuntimeAlerts")
        return "\(heading)\n\(message(for: error))"
    }
}

extension MacCartridgeSaveImport.RecoveryRequired: LocalizableStudioError {
    var alertMessage: String {
        let title = String(localized: "runtime.battery.importRecoveryRequired",
                           defaultValue: "无法完全恢复导入前的卡带存档或备份。", table: "RuntimeAlerts")
        let details = [title, RuntimeAlerts.message(for: cause),
                       backupError.map { RuntimeAlerts.message(for: $0) }].compactMap { $0 }
        return details.joined(separator: "\n")
    }
}

extension BatterySaveStore.WriteFailure: LocalizableStudioError {
    var alertMessage: String {
        let fileName = destination.lastPathComponent
        let detail = cause.localizedDescription
        return String(localized: "runtime.battery.writeFailed",
                      defaultValue: "保存失败：无法写入「\(fileName)」。\(detail)", table: "RuntimeAlerts")
    }
}

extension SnapshotStore.Failure: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .missing:
            return String(localized: "runtime.state.missing", defaultValue: "找不到这个即时存档文件。", table: "RuntimeAlerts")
        case .malformed:
            return String(localized: "runtime.state.invalid", defaultValue: "即时存档文件无效。", table: "RuntimeAlerts")
        case .incompatible:
            return String(localized: "runtime.state.incompatible",
                          defaultValue: "这个即时存档来自不同的游戏文件或内核构建。", table: "RuntimeAlerts")
        }
    }
}

extension SnapshotRequestIssue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .loadUnsupported:
            return String(localized: "runtime.state.loadUnsupported",
                          defaultValue: "当前内核无法读取即时存档。", table: "RuntimeAlerts")
        case .alternateBackupUnavailable:
            return String(localized: "runtime.state.alternateBackupUnavailable",
                          defaultValue: "请先在游戏库核对并切换同一份 3DS 备份。", table: "RuntimeAlerts")
        }
    }
}

extension Slot2Library.StaleSelection: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .game:
            return String(localized: "runtime.slot2.staleGame",
                          defaultValue: "游戏库中的卡带或单人进度已变更，请重新打开双卡设置。", table: "RuntimeAlerts")
        case .record:
            return String(localized: "runtime.slot2.staleRecord",
                          defaultValue: "找不到所选的双卡存档记录。", table: "RuntimeAlerts")
        }
    }
}

extension SoftwareEmulationError: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .alreadyRunning:
            return String(localized: "runtime.session.alreadyRunning", defaultValue: "请先关闭当前游戏。", table: "RuntimeAlerts")
        case .inactive:
            return String(localized: "runtime.session.inactive", defaultValue: "请先启动游戏。", table: "RuntimeAlerts")
        case .unsupportedPlatform:
            return String(localized: "runtime.session.unsupportedPlatform", defaultValue: "当前版本无法启动该平台的游戏。",
                          table: "RuntimeAlerts")
        case .invalidBundledCoreManifest:
            return String(localized: "runtime.session.invalidBundledCoreManifest",
                          defaultValue: "内置模拟核心的能力清单无效。", table: "RuntimeAlerts")
        case .launchFailed(let detail, let needsDSSystemFiles):
            let message = detail.isEmpty
                ? String(localized: "runtime.session.launchFailed", defaultValue: "无法启动游戏。", table: "RuntimeAlerts")
                : detail
            return needsDSSystemFiles ? dsSystemGuidance(message) : message
        case .dsBootFailed(let issue, let diagnostic):
            NSLog("Handheld Studio DS boot: %@", diagnostic)
            return dsSystemGuidance(RuntimeAlerts.message(for: issue))
        case .dsLaunchFailed(let failure):
            return RuntimeAlerts.message(for: failure)
        case .halted(let failure):
            if let detail = failure.diagnostic, !detail.isEmpty { return detail }
            return String(localized: "runtime.session.halted", defaultValue: "游戏已停止运行。", table: "RuntimeAlerts")
        case .incompatibleBattery(let name):
            return String(localized: "runtime.battery.incompatible",
                          defaultValue: "游戏内存档 \(name) 与当前核心不兼容，已保留原文件。", table: "RuntimeAlerts")
        case .invalidBatterySize:
            return String(localized: "runtime.battery.invalidSize", defaultValue: "游戏内存档大小异常。", table: "RuntimeAlerts")
        case .invalidGBAClock:
            return String(localized: "runtime.battery.invalidGBAClock", defaultValue: "无法读取 GBA 实时时钟资料。",
                          table: "RuntimeAlerts")
        case .saveUnsupported:
            return String(localized: "runtime.state.saveUnsupported",
                          defaultValue: "当前内核无法创建即时存档。", table: "RuntimeAlerts")
        case .saveFailed:
            return String(localized: "runtime.state.saveFailed",
                          defaultValue: "模拟器未能创建即时存档。", table: "RuntimeAlerts")
        case .invalidState:
            return RuntimeAlerts.message(for: SnapshotStore.Failure.malformed)
        case .incompatibleState:
            return RuntimeAlerts.message(for: SnapshotStore.Failure.incompatible)
        case .loadFailed:
            return String(localized: "runtime.state.loadFailed",
                          defaultValue: "内核未能载入这个即时存档。", table: "RuntimeAlerts")
        case .invalidCheat:
            return String(localized: "runtime.cheat.invalid", defaultValue: "这个金手指代码的格式无效。", table: "RuntimeAlerts")
        case .tooManyCheats:
            return String(localized: "runtime.cheat.limitReached", defaultValue: "这款游戏已保存 256 条金手指。", table: "RuntimeAlerts")
        case .cheatsUnsupported:
            return String(localized: "runtime.cheat.unsupported", defaultValue: "当前游戏暂时不支持金手指。", table: "RuntimeAlerts")
        case .cheatApplicationFailed:
            return String(localized: "runtime.cheat.applyFailed", defaultValue: "模拟器未能应用金手指。", table: "RuntimeAlerts")
        }
    }
}

extension MacCheatTransaction.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidList:
            let maximum = String(GameCheat.maximumEntries)
            return String(localized: "runtime.cheat.invalidList",
                          defaultValue: "请检查作弊码列表。每款游戏最多可保存 \(maximum) 条。", table: "RuntimeAlerts")
        case .invalidName:
            return String(localized: "runtime.cheat.invalidName",
                          defaultValue: "每条作弊码需要一个 1 至 80 个字符的名称。", table: "RuntimeAlerts")
        case .invalidCode(let name):
            return String(localized: "runtime.cheat.invalidNamedCode",
                          defaultValue: "请检查「\(name)」的代码格式。", table: "RuntimeAlerts")
        case .clearFailed:
            return String(localized: "runtime.cheat.clearFailed",
                          defaultValue: "内核无法清除作弊码。", table: "RuntimeAlerts")
        case .rejected(let name):
            return String(localized: "runtime.cheat.applyRejected",
                          defaultValue: "内核无法设置「\(name)」。", table: "RuntimeAlerts")
        }
    }
}

extension AzaharSDCard.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .unreadableSettings:
            return String(localized: "runtime.azaharSD.unreadableSettings",
                          defaultValue: "无法读取 Azahar 的存储设置。请从模拟器确认 SDMC 路径。", table: "RuntimeAlerts")
        case .customLocation:
            return String(localized: "runtime.azaharSD.customLocation",
                          defaultValue: "请从 Azahar 的存储设置确认路径，然后选择「自选 SD 卡目录」。", table: "RuntimeAlerts")
        case .invalidCard:
            return String(localized: "runtime.azaharSD.invalidCard",
                          defaultValue: "请选择 Azahar 的 SDMC 目录，其中包含 Nintendo 3DS 文件夹。", table: "RuntimeAlerts")
        case .sharedWirelessStorage:
            return String(localized: "runtime.azaharSD.sharedWirelessStorage",
                          defaultValue: "Azahar 的联机存储指向玩家目录以外。请为该玩家选择联机目录内的 SD 卡和 NAND。", table: "RuntimeAlerts")
        case .virtualSDDisabled:
            return String(localized: "runtime.azaharSD.virtualSDDisabled",
                          defaultValue: "所选 Azahar 配置已关闭虚拟 SD 卡。请先在 Azahar 启用虚拟 SD 卡。", table: "RuntimeAlerts")
        }
    }
}

extension ThreeDSUpdateStore.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .wrongTitle:
            return String(localized: "runtime.threeDSUpdateStore.wrongTitle",
                          defaultValue: "这个更新包与游戏本体的 Title ID 不匹配。", table: "RuntimeAlerts")
        case .unsafeLayout:
            return String(localized: "runtime.threeDSUpdateStore.unsafeLayout",
                          defaultValue: "3DS 更新目录含有无法识别的文件或链接。", table: "RuntimeAlerts")
        case .changedVersion:
            return String(localized: "runtime.threeDSUpdateStore.changedVersion",
                          defaultValue: "缓存的更新内容已变化。请重新检查游戏更新。", table: "RuntimeAlerts")
        case .busy:
            return String(localized: "runtime.threeDSUpdateStore.busy",
                          defaultValue: "此游戏的更新配置正在写入。", table: "RuntimeAlerts")
        }
    }
}

extension DSSystemImages.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .changedImage(let kind):
            return String(localized: "runtime.dsSystemImages.changedImage",
                          defaultValue: "DS 系统文件「\(kind.rawValue)」已失效。请重新导入此文件。", table: "RuntimeAlerts")
        }
    }
}

extension DSWorkingImages.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidDirectory:
            return String(localized: "runtime.dsWorkingImages.invalidDirectory",
                          defaultValue: "无法访问 DS 系统资料的工作目录。", table: "RuntimeAlerts")
        case .invalidImage(let kind):
            return String(localized: "runtime.dsWorkingImages.invalidImage",
                          defaultValue: "无法使用 DS 系统资料的工作文件 \(kind.rawValue)。", table: "RuntimeAlerts")
        }
    }
}

extension EmulationCheatList.RollbackFailure: LocalizableStudioError {
    var alertMessage: String {
        let message = RuntimeAlerts.message(for: original)
        return "\(message)\n\(RuntimeAlerts.cheatRollbackMessage(for: rollback))"
    }
}

private func dsSystemGuidance(_ message: String) -> String {
    String(localized: "runtime.session.dsSystemFilesRequired",
           defaultValue: "\(message)\n可在游戏库的「DS 系统资料」中导入自己的 BIOS 和固件备份。",
           table: "RuntimeAlerts")
}

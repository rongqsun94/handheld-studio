import Foundation
import ROMCatalog
import StudioCoreSupport

enum IPadRuntimeMessages {
    enum Operation {
        case launch, saveState, loadState, updateCheats
    }

    enum ImportTarget {
        case game, dsSystemFiles
    }

    enum Labels {
        static var okay: String {
            String(localized: "ipad.action.ok", defaultValue: "好", table: "RuntimeAlerts")
        }

        static var done: String {
            String(localized: "ipad.action.done", defaultValue: "完成", table: "RuntimeAlerts")
        }

        static var importFromFiles: String {
            String(localized: "ipad.library.importFromFiles", defaultValue: "从文件导入", table: "RuntimeAlerts")
        }

        static var dsSystemFiles: String {
            String(localized: "ipad.library.dsSystemFiles", defaultValue: "DS 系统资料", table: "RuntimeAlerts")
        }

        static var guide: String {
            String(localized: "ipad.guide.title", defaultValue: "使用指引", table: "RuntimeAlerts")
        }

        static var startingGame: String {
            String(localized: "ipad.player.startingGame", defaultValue: "正在启动游戏…", table: "RuntimeAlerts")
        }

        static var cheats: String {
            String(localized: "ipad.cheats.title", defaultValue: "金手指", table: "RuntimeAlerts")
        }

        static var lanUpload: String {
            String(localized: "runtime.lanUpload.view.title", defaultValue: "局域网上传", table: "RuntimeAlerts")
        }
    }

    static func importFailure(_ error: Error, fileName: String? = nil, target: ImportTarget = .game) -> String {
        if let issue = error as? DSSystemImages.Issue { return message(for: issue) }
        let detail: String
        if let issue = error as? IPadImportIssue {
            detail = message(for: issue)
        } else {
            let diagnostic = error.localizedDescription
            detail = switch target {
            case .game:
                String(localized: "runtime.import.gameFileFailed", defaultValue: "无法导入游戏文件。\n\(diagnostic)", table: "RuntimeAlerts")
            case .dsSystemFiles:
                String(localized: "runtime.import.dsFileFailed", defaultValue: "无法导入 DS 系统文件。\n\(diagnostic)", table: "RuntimeAlerts")
            }
        }
        guard let fileName else { return detail }
        return "\(fileName) · \(detail)"
    }

    static func failure(_ error: Error, doing operation: Operation) -> String {
        switch error {
        case IPadRuntimeIssue.missingCore(let name): return missingCore(name)
        case let issue as SoftwareEmulationError: return message(for: issue)
        case let issue as EmulationCheatList.RollbackFailure: return message(for: issue)
        case let issue as DSSystemImages.Issue: return message(for: issue)
        case let issue as DSWorkingImages.Issue: return message(for: issue)
        default: break
        }

        let diagnostic = error.localizedDescription
        return switch operation {
        case .launch:
            launchFailure(diagnostic)
        case .saveState:
            String(localized: "runtime.state.writeError", defaultValue: "无法写入即时存档。\n\(diagnostic)", table: "RuntimeAlerts")
        case .loadState:
            String(localized: "runtime.state.readError", defaultValue: "无法读取即时存档。\n\(diagnostic)", table: "RuntimeAlerts")
        case .updateCheats:
            String(localized: "runtime.cheat.updateError", defaultValue: "无法更新金手指。\n\(diagnostic)", table: "RuntimeAlerts")
        }
    }

    private static func message(for issue: IPadImportIssue) -> String {
        switch issue {
        case .unsupportedROMType:
            return String(localized: "runtime.import.unsupportedROMType",
                          defaultValue: "请选择 .gb、.gbc、.gba 或 .nds 游戏文件。", table: "RuntimeAlerts")
        case .invalidROM:
            return String(localized: "runtime.import.invalidROM",
                          defaultValue: "无法识别游戏。请检查文件格式和卡带备份是否完整。", table: "RuntimeAlerts")
        case .unreadableDuplicate:
            return String(localized: "runtime.import.unreadableDuplicate",
                          defaultValue: "游戏库中已有这份备份，但原文件无法读取。", table: "RuntimeAlerts")
        case .unsupportedDSFileName:
            return String(localized: "runtime.import.unsupportedDSFileName",
                          defaultValue: "请选择 bios7.bin、bios9.bin 或 firmware.bin。", table: "RuntimeAlerts")
        case .invalidDSImage(let kind):
            return String(localized: "runtime.import.invalidDSImage",
                          defaultValue: "\(kind.rawValue) 的大小或格式不正确。", table: "RuntimeAlerts")
        case .invalidSourceFile:
            return String(localized: "runtime.import.invalidSourceFile",
                          defaultValue: "文件为空、过大或无法读取。", table: "RuntimeAlerts")
        case .sourceChanged:
            return String(localized: "runtime.import.sourceChanged",
                          defaultValue: "读取时文件发生了变化，请重新导入。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: DSSystemImages.Issue) -> String {
        switch issue {
        case .changedImage(let kind):
            return String(localized: "runtime.dsSystemImages.changedImage",
                          defaultValue: "DS 系统文件「\(kind.rawValue)」已失效。请重新导入此文件。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: DSWorkingImages.Issue) -> String {
        switch issue {
        case .invalidDirectory:
            return String(localized: "runtime.dsWorkingImages.invalidDirectory",
                          defaultValue: "无法访问 DS 系统资料的工作目录。", table: "RuntimeAlerts")
        case .invalidImage(let kind):
            return String(localized: "runtime.dsWorkingImages.invalidImage",
                          defaultValue: "无法使用 DS 系统资料的工作文件 \(kind.rawValue)。", table: "RuntimeAlerts")
        }
    }

    static func message(for error: SoftwareEmulationError) -> String {
        switch error {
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
            let message = launchFailure(detail)
            return needsDSSystemFiles ? dsSystemGuidance(message) : message
        case .dsBootFailed(let issue, let diagnostic):
            NSLog("Handheld Studio DS boot: %@", diagnostic)
            return dsSystemGuidance(message(for: issue))
        case .dsLaunchFailed(let failure):
            return message(for: failure)
        case .halted(let failure):
            let title = String(localized: "runtime.session.halted", defaultValue: "游戏已停止运行。", table: "RuntimeAlerts")
            return withDiagnostic(title, failure.diagnostic)
        case .incompatibleBattery(let name):
            return String(localized: "runtime.battery.incompatible",
                          defaultValue: "游戏内存档 \(name) 与当前核心不兼容，已保留原文件。", table: "RuntimeAlerts")
        case .invalidBatterySize:
            return String(localized: "runtime.battery.invalidSize", defaultValue: "游戏内存档大小异常。", table: "RuntimeAlerts")
        case .invalidGBAClock:
            return String(localized: "runtime.battery.invalidGBAClock", defaultValue: "无法读取 GBA 实时时钟资料。",
                          table: "RuntimeAlerts")
        case .saveUnsupported:
            return String(localized: "runtime.state.saveUnsupported", defaultValue: "这个游戏暂时无法创建即时存档。",
                          table: "RuntimeAlerts")
        case .saveFailed:
            return String(localized: "runtime.state.saveFailed", defaultValue: "模拟器未能创建即时存档。", table: "RuntimeAlerts")
        case .invalidState:
            return String(localized: "runtime.state.invalid", defaultValue: "即时存档无效。", table: "RuntimeAlerts")
        case .incompatibleState:
            return String(localized: "runtime.state.incompatible", defaultValue: "即时存档需要相同的游戏和系统资料，以及兼容的核心。",
                          table: "RuntimeAlerts")
        case .loadFailed:
            return String(localized: "runtime.state.loadFailed", defaultValue: "模拟器未能读取即时存档。", table: "RuntimeAlerts")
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

    private static func launchFailure(_ diagnostic: String) -> String {
        let title = String(localized: "runtime.session.launchFailed", defaultValue: "无法启动游戏。", table: "RuntimeAlerts")
        return withDiagnostic(title, diagnostic)
    }

    private static func withDiagnostic(_ title: String, _ diagnostic: String?) -> String {
        guard let diagnostic, !diagnostic.isEmpty, diagnostic != title else { return title }
        return "\(title)\n\(diagnostic)"
    }

    static func message(for failure: EmulationCheatList.RollbackFailure) -> String {
        let primary = failure.original is EmulationCheatList.ApplyError
            ? message(for: .cheatApplicationFailed)
            : ((failure.original as? SoftwareEmulationError).map(message(for:)) ?? failure.original.localizedDescription)
        let heading = String(localized: "runtime.cheat.rollbackFailed",
                             defaultValue: "无法恢复之前的金手指。请重新打开游戏。", table: "RuntimeAlerts")
        let detail: String
        switch failure.rollback as? EmulationCheatList.ApplyError {
        case .clearFailed:
            detail = String(localized: "runtime.cheat.clearFailed", defaultValue: "内核无法清除作弊码。", table: "RuntimeAlerts")
        case .rejected(let index):
            detail = String(localized: "runtime.cheat.restoreRejected",
                            defaultValue: "内核无法恢复之前启用的第 \(String(index + 1)) 条金手指。", table: "RuntimeAlerts")
        case nil:
            detail = failure.rollback.localizedDescription
        }
        return "\(primary)\n\(heading)\n\(detail)"
    }

    private static func dsSystemGuidance(_ message: String) -> String {
        String(localized: "runtime.session.dsSystemFilesRequired",
               defaultValue: "\(message)\n可在游戏库的「DS 系统资料」中导入自己的 BIOS 和固件备份。",
               table: "RuntimeAlerts")
    }

    private static func message(for issue: DSBootIssue) -> String {
        switch issue {
        case .missingSystemFiles:
            return String(localized: "runtime.dsBoot.missingSystemFiles",
                          defaultValue: "这款 DS 游戏需要可用的原机 BIOS 和 DS 模式固件。",
                          table: "RuntimeAlerts")
        case .unreadableSecureArea:
            return String(localized: "runtime.dsBoot.unreadableSecureArea",
                          defaultValue: "无法解读 DS 卡带备份的安全启动区。请核对卡带备份与导入的原机 BIOS。",
                          table: "RuntimeAlerts")
        }
    }

    private static func message(for failure: DSNativeLaunchFailure) -> String {
        let fallback = failure.legacyDiagnostic.isEmpty
            ? String(localized: "runtime.dsLaunch.failed", defaultValue: "无法启动 DS 会话。", table: "RuntimeAlerts")
            : failure.legacyDiagnostic
        let key = "runtime.dsLaunch.reason.\(failure.reason.rawValue)"
        var message = Bundle.main.localizedString(forKey: key, value: fallback, table: "RuntimeAlerts")
        if let detail = failure.coreDetail, detail != message { message += "\n\(detail)" }
        if let scale = failure.rendererScale {
            message += "\n" + String(localized: "runtime.dsLaunch.scale",
                                     defaultValue: "请求的分辨率为 \(String(scale))×。", table: "RuntimeAlerts")
        }
        if let code = failure.systemError {
            let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
            message += "\n" + String(localized: "runtime.dsLaunch.posix",
                                     defaultValue: "系统错误 \(String(code))。\(cause)", table: "RuntimeAlerts")
        }
        return message
    }

    private static func missingCore(_ name: String) -> String {
        String(localized: "runtime.core.missing", defaultValue: "安装包缺少 \(name) 模拟核心。请重新构建并安装 Handheld Studio。",
               table: "RuntimeAlerts")
    }

    static func importedDSFile(_ name: String) -> String {
        String(localized: "ipad.dsSetup.importedFile", defaultValue: "已导入 \(name)", table: "RuntimeAlerts")
    }

    static var unnamedCheat: String {
        String(localized: "ipad.cheats.defaultName", defaultValue: "金手指", table: "RuntimeAlerts")
    }

    static func message(for issue: BatterySaveStore.WriteFailure) -> String {
        let fileName = issue.destination.lastPathComponent
        let detail = issue.cause.localizedDescription
        return String(localized: "runtime.battery.writeFailed",
                      defaultValue: "保存游戏进度失败。无法写入「\(fileName)」。\(detail)", table: "RuntimeAlerts")
    }

    static func closeFailure(_ issue: BatterySaveStore.WriteFailure) -> String {
        let path = issue.destination.path
        let detail = issue.cause.localizedDescription
        return String(localized: "runtime.battery.closeFailed",
                      defaultValue: "无法保存游戏进度，游戏仍然打开。请检查设备的可用空间和存档路径，再点「游戏库」重试。\n\n\(path)\n\(detail)",
                      table: "RuntimeAlerts")
    }

    static func audioUnavailable(_ error: Error) -> String {
        let detail: String
        switch error as? AudioOutputError {
        case .invalidFormat?:
            detail = String(localized: "runtime.audio.invalidFormat", defaultValue: "无法初始化声音。", table: "RuntimeAlerts")
        case .bufferUnavailable?:
            detail = String(localized: "runtime.audio.bufferUnavailable", defaultValue: "无法分配声音缓冲区。", table: "RuntimeAlerts")
        case nil:
            detail = error.localizedDescription
        }
        return String(localized: "runtime.audio.unavailable", defaultValue: "无法播放声音。\(detail)", table: "RuntimeAlerts")
    }
}

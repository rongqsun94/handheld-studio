import Foundation
import ModernPlatforms
import ROMCatalog
import StudioCoreSupport

enum RuntimeAlerts {
    static func message(for error: Error) -> String {
        switch error {
        case let issue as StudioCoordinator.Issue: return message(for: issue)
        case let error as MacLaunchError: return message(for: error)
        case let error as ModernLaunchError: return message(for: error)
        case let issue as ThreeDSUpdateArchive.Issue: return message(for: issue)
        case let issue as SwitchDLCArchive.Issue: return message(for: issue)
        case let issue as SwitchDLCArchive.ExternalDLCIssue: return message(for: issue)
        case let issue as SwitchUpdateValidation.Issue: return message(for: issue)
        case let issue as RyubingUpdateStore.Issue: return message(for: issue)
        case let issue as SwitchModShelf.Issue: return message(for: issue)
        case let issue as SwitchSaveTransfer.Issue: return message(for: issue)
        case let issue as SwitchCompressedArchive.Issue: return message(for: issue)
        case let issue as SwitchCompressedArchive.NCZIssue: return message(for: issue)
        case let issue as SwitchContainerInspection.Issue: return message(for: issue)
        case let issue as SwitchSplitBackup.Issue: return message(for: issue)
        case let issue as ROMArchiveImport.Issue: return message(for: issue)
        case let issue as CartridgePatch.Failure: return message(for: issue)
        case let issue as CartridgePatchChecksum.Issue: return message(for: issue)
        case let issue as AzaharSDCard.Issue: return message(for: issue)
        case let issue as ThreeDSTexturePack.Issue: return message(for: issue)
        case let issue as ThreeDSUpdateStore.Issue: return message(for: issue)
        case let failure as ThreeDSWirelessUpdates.Failure: return message(for: failure)
        case let issue as DSSystemImages.Issue: return message(for: issue)
        case let issue as DSWorkingImages.Issue: return message(for: issue)
        case let issue as DSBootIssue: return message(for: issue)
        case let issue as DSNativeLaunchFailure: return message(for: issue)
        case let issue as DSiGameProfile.Issue: return message(for: issue)
        case let issue as DSiCompanion.Issue: return message(for: issue)
        case let issue as LocalWirelessSession.LinkError: return message(for: issue)
        case let issue as EdenWirelessContentIssue: return message(for: issue)
        case let issue as RyubingWirelessContentOverlay.Issue: return message(for: issue)
        case let issue as RyubingWirelessProfiles.Issue: return message(for: issue)
        case let issue as AzaharVulkanResolution.Issue: return message(for: issue)
        case let issue as EdenContentError: return message(for: issue)
        case let issue as EdenMotionConfigurationIssue: return message(for: issue)
        case let issue as RyubingGameGraphics.Issue: return message(for: issue)
        case let issue as BatterySaveStore.WriteFailure: return message(for: issue)
        case let issue as MacCartridgeSaveImport.RecoveryRequired: return message(for: issue)
        case let issue as GameBoyBatteryImport.RecoveryRequired: return message(for: issue)
        case let issue as MacCartridgeSaveError: return message(for: issue)
        case let issue as GameplayCaptureIssue: return message(for: issue)
        case let issue as InputReplay.Issue: return message(for: issue)
        case let issue as InputReplaySessionIssue: return message(for: issue)
        case let issue as SnapshotStore.Failure: return message(for: issue)
        case let issue as SnapshotRequestIssue: return message(for: issue)
        case let issue as Slot2Library.StaleSelection: return message(for: issue)
        case let issue as SoftwareEmulationError: return message(for: issue)
        case let issue as MacCheatTransaction.Issue: return message(for: issue)
        case let failure as EmulationCheatList.RollbackFailure:
            return "\(message(for: failure.original))\n\(cheatRollbackMessage(for: failure.rollback))"
        default: return error.localizedDescription
        }
    }

    private static func message(for error: ModernLaunchError) -> String {
        switch error {
        case .fileNotReadable(let url):
            return String(localized: "runtime.externalLaunch.fileNotReadable",
                          defaultValue: "无法读取游戏文件「\(url.lastPathComponent)」。", table: "RuntimeAlerts")
        case .unsupportedFormat(let platform):
            return String(localized: "runtime.externalLaunch.unsupportedFormat",
                          defaultValue: "这个文件不是 \(platform.displayName) 支持的游戏格式。", table: "RuntimeAlerts")
        case .packageRequiresInstallation:
            return String(localized: "runtime.externalLaunch.packageRequiresInstallation",
                          defaultValue: "请在 Azahar 中安装 CIA 或 ZCIA 软件包，再从 Azahar 的游戏列表启动。",
                          table: "RuntimeAlerts")
        case .invalidCompressedThreeDSImage:
            return String(localized: "runtime.externalLaunch.invalidCompressedThreeDSImage",
                          defaultValue: "无法启动压缩的 3DS 游戏。请检查文件是否完整，并确认其中是可执行的卡带或自制游戏。",
                          table: "RuntimeAlerts")
        case .encryptedCompressedThreeDSImage:
            return String(localized: "runtime.externalLaunch.encryptedCompressedThreeDSImage",
                          defaultValue: "当前 Azahar 需要已解密的 3DS 游戏备份。", table: "RuntimeAlerts")
        case .emulatorNotFound(let engine):
            return String(localized: "runtime.externalLaunch.emulatorNotFound",
                          defaultValue: "请安装 \(engine.name)，或选择对应的 .app 文件。", table: "RuntimeAlerts")
        case .emulatorAlreadyRunning(let engine):
            return String(localized: "runtime.externalLaunch.emulatorAlreadyRunning",
                          defaultValue: "\(engine.name) 已在运行。退出它后可从这里启动另一款游戏。", table: "RuntimeAlerts")
        case .emulatorExited(let engine, let status):
            return String(localized: "runtime.externalLaunch.emulatorExited",
                          defaultValue: "\(engine.name) 启动后立刻退出（代码 \(String(status))）。请直接打开模拟器检查其提示。",
                          table: "RuntimeAlerts")
        case .switchEngineFailed(let engine, let status, let signaled):
            if signaled {
                return String(localized: "runtime.externalLaunch.switchEngineSignaled",
                              defaultValue: "\(engine.name) 意外退出（系统信号 \(String(status))）。", table: "RuntimeAlerts")
            }
            return String(localized: "runtime.externalLaunch.switchEngineFailed",
                          defaultValue: "\(engine.name) 意外退出（退出代码 \(String(status))）。", table: "RuntimeAlerts")
        case .azaharCompatibilityMissing:
            return String(localized: "runtime.externalLaunch.azaharCompatibilityMissing",
                          defaultValue: "兼容模式需要 Engines 目录下的 \(AzaharCompatibility.bundleName)。可在游戏的启动方式菜单中切换版本。",
                          table: "RuntimeAlerts")
        case .azaharProfileConflict:
            return String(localized: "runtime.externalLaunch.azaharProfileConflict",
                          defaultValue: "无法为兼容版 Azahar 建立独立资料目录。请检查目录链接及应用旁的便携 user 文件夹。",
                          table: "RuntimeAlerts")
        case .azaharUpdateInProgress:
            return String(localized: "runtime.externalLaunch.azaharUpdateInProgress",
                          defaultValue: "正在写入 3DS 资料。完成后就可以启动游戏。", table: "RuntimeAlerts")
        case .azaharUpdateEngineRunning:
            return String(localized: "runtime.externalLaunch.azaharUpdateEngineRunning",
                          defaultValue: "请退出正在运行的 3DS 游戏和 Azahar，再更改更新。", table: "RuntimeAlerts")
        case .switchSaveTransferInProgress:
            return String(localized: "runtime.externalLaunch.switchSaveTransferInProgress",
                          defaultValue: "Switch 存档正在复制。请等复制完成后启动。", table: "RuntimeAlerts")
        case .switchEngineRunning:
            return String(localized: "runtime.externalLaunch.switchEngineRunning",
                          defaultValue: "请退出 Eden、Ryubing 和 Switch 联机会话，再复制存档。", table: "RuntimeAlerts")
        case .switchUpdateInProgress:
            return String(localized: "runtime.externalLaunch.switchUpdateInProgress",
                          defaultValue: "正在保存 Switch 游戏内容设置。请稍后启动。", table: "RuntimeAlerts")
        case .ryubingUpdateEngineRunning:
            return String(localized: "runtime.externalLaunch.ryubingUpdateEngineRunning",
                          defaultValue: "请退出 Ryubing，再保存游戏内容设置。", table: "RuntimeAlerts")
        case .edenPortableUpdate:
            return String(localized: "runtime.externalLaunch.edenPortableUpdate",
                          defaultValue: "请在便携版 Eden 的 Add-Ons 中选择更新或 DLC。", table: "RuntimeAlerts")
        case .edenPortableGraphics:
            return String(localized: "runtime.externalLaunch.edenPortableGraphics",
                          defaultValue: "便携版 Eden 使用自己的画质设置。可在游戏的 Eden 属性中修改，或在工作台选择「沿用模拟器」。",
                          table: "RuntimeAlerts")
        case .edenUpdateConfigurationInvalid:
            return String(localized: "runtime.externalLaunch.edenUpdateConfigurationInvalid",
                          defaultValue: "无法为本次 Eden 启动准备游戏内容配置。", table: "RuntimeAlerts")
        case .switchUpdateInvalid:
            return String(localized: "runtime.externalLaunch.switchUpdateInvalid",
                          defaultValue: "无法读取这个更新包。请选择含 NCA 的完整 NSP 或 XCI。", table: "RuntimeAlerts")
        }
    }

    static func externalGameClosed(_ title: String, failure: ModernLaunchError) -> String {
        let detail = message(for: failure)
        return String(localized: "runtime.externalLaunch.gameClosed",
                      defaultValue: "「\(title)」已关闭。\n\(detail)", table: "RuntimeAlerts")
    }

    private static func message(for issue: ThreeDSUpdateArchive.Issue) -> String {
        switch issue {
        case .invalidArchive:
            return String(localized: "runtime.threeDSArchive.invalidArchive",
                          defaultValue: "无法读取这个 CIA 文件的结构。", table: "RuntimeAlerts")
        case .invalidMetadata:
            return String(localized: "runtime.threeDSArchive.invalidMetadata",
                          defaultValue: "CIA 的内容清单缺失、损坏或校验失败。", table: "RuntimeAlerts")
        case .notUpdate:
            return String(localized: "runtime.threeDSArchive.notUpdate",
                          defaultValue: "请选择 3DS 游戏更新 CIA。这个包的 Title ID 对应其他内容。", table: "RuntimeAlerts")
        case .notApplication:
            return String(localized: "runtime.threeDSArchive.notApplication",
                          defaultValue: "请选择 3DS 游戏本体或试玩版 CIA。这个包的 Title ID 对应其他内容。", table: "RuntimeAlerts")
        case .wrongTitle:
            return String(localized: "runtime.threeDSArchive.wrongTitle",
                          defaultValue: "CIA 的 Title ID 与其程序或所选 3DS 游戏不匹配。", table: "RuntimeAlerts")
        case .encrypted:
            return String(localized: "runtime.threeDSArchive.encrypted",
                          defaultValue: "请选择已完整解密的 3DS CIA。", table: "RuntimeAlerts")
        case .invalidContent:
            return String(localized: "runtime.threeDSArchive.invalidContent",
                          defaultValue: "CIA 中缺少可用的程序，或内容范围无效。", table: "RuntimeAlerts")
        case .hashMismatch:
            return String(localized: "runtime.threeDSArchive.hashMismatch",
                          defaultValue: "CIA 内容的 SHA-256 校验失败。请检查备份文件。", table: "RuntimeAlerts")
        case .changedSource:
            return String(localized: "runtime.threeDSArchive.changedSource",
                          defaultValue: "CIA 文件在检查后发生变化。请重新选择。", table: "RuntimeAlerts")
        case .invalidDestination:
            return String(localized: "runtime.threeDSArchive.invalidDestination",
                          defaultValue: "无法写入 CIA 的暂存位置。请检查目录和目标文件。", table: "RuntimeAlerts")
        }
    }

    private static func message(for issue: SwitchDLCArchive.Issue) -> String {
        switch issue {
        case .missingHeaderKey:
            return String(localized: "runtime.switchDLC.missingHeaderKey",
                          defaultValue: "请先在所选模拟器的系统资料中配置可读取的 NCA 头部密钥。", table: "RuntimeAlerts")
        case .unreadableHeader:
            return String(localized: "runtime.switchDLC.unreadableHeader",
                          defaultValue: "无法读取包内的 NCA 头部。请检查文件和所选模拟器的系统资料。", table: "RuntimeAlerts")
        case .noMatchingContent:
            return String(localized: "runtime.switchDLC.noMatchingContent",
                          defaultValue: "此包没有与这个本体 Title ID 匹配的 DLC。", table: "RuntimeAlerts")
        case .mixedContent:
            return String(localized: "runtime.switchDLC.mixedContent",
                          defaultValue: "请选择单独的 DLC 包。这个文件还包含其他游戏内容。", table: "RuntimeAlerts")
        }
    }

    private static func message(for issue: SwitchDLCArchive.ExternalDLCIssue) -> String {
        switch issue {
        case .sourceChanged:
            return String(localized: "runtime.switchDLC.sourceChanged",
                          defaultValue: "读取期间 Switch 附加内容包发生变化。请重新启动游戏。", table: "RuntimeAlerts")
        case .destinationExists:
            return String(localized: "runtime.switchDLC.destinationExists",
                          defaultValue: "Switch 附加内容临时文件已存在。请重新启动游戏。", table: "RuntimeAlerts")
        case .exceedsLimit:
            return String(localized: "runtime.switchDLC.exceedsLimit",
                          defaultValue: "Switch 附加内容超出可用存储空间或文件大小限制。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: DSBootIssue) -> String {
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

    static func message(for failure: DSNativeLaunchFailure) -> String {
        if let issue = failure.bootIssue { return message(for: issue) }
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
        return String(localized: "runtime.audio.unavailable", defaultValue: "声音暂不可用：\(detail)", table: "RuntimeAlerts")
    }
}

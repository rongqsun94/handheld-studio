import Foundation
import ModernPlatforms

extension RuntimeAlerts {
    static func externalGameClosed(_ title: String, failure: ModernLaunchError) -> String {
        let detail = failure.alertMessage
        return String(localized: "runtime.externalLaunch.gameClosed",
                      defaultValue: "「\(title)」已关闭。\n\(detail)", table: "RuntimeAlerts")
    }
}

extension MacLaunchError: LocalizableStudioError {
    var alertMessage: String {
        switch self {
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

extension ModernLaunchError: LocalizableStudioError {
    var alertMessage: String {
        switch self {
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
}

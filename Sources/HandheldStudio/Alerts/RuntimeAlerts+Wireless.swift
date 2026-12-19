import Foundation
import ModernPlatforms

extension RuntimeAlerts {
    static func wirelessThreeDSUpdateLabel(_ selection: ThreeDSWirelessUpdates.Selection) -> String {
        switch selection {
        case .baseGame:
            return String(localized: "runtime.wireless.threeDSUpdate.baseGame", defaultValue: "本体", table: "RuntimeAlerts")
        case .installed(let version?):
            let number = String(version)
            return String(localized: "runtime.wireless.threeDSUpdate.version",
                          defaultValue: "更新包 TMD \(number)", table: "RuntimeAlerts")
        case .installed(nil):
            return String(localized: "runtime.wireless.threeDSUpdate.installed",
                          defaultValue: "已安装的更新", table: "RuntimeAlerts")
        }
    }

    static func wirelessSwitchContentLabel(_ selection: WirelessContentSelection) -> String {
        let update: String? = switch selection.update {
        case nil: nil
        case .package(let name): name
        case .baseGame:
            String(localized: "runtime.wireless.content.baseGame", defaultValue: "本体", table: "RuntimeAlerts")
        case .disabled:
            String(localized: "runtime.wireless.content.updateDisabled",
                   defaultValue: "本体（禁用更新）", table: "RuntimeAlerts")
        }
        let dlc: String? = switch selection.dlc {
        case nil: nil
        case .disabled:
            String(localized: "runtime.wireless.content.dlcDisabled", defaultValue: "禁用 DLC", table: "RuntimeAlerts")
        case .packages(let count):
            String(localized: "runtime.wireless.content.dlcPackages",
                   defaultValue: "DLC 包 × \(String(count))", table: "RuntimeAlerts")
        case .entries(let count):
            String(localized: "runtime.wireless.content.dlcEntries",
                   defaultValue: "DLC \(String(count)) 项", table: "RuntimeAlerts")
        }
        return [update, dlc].compactMap { $0 }.joined(separator: " · ")
    }
}

extension ThreeDSWirelessUpdates.Failure: LocalizableStudioError {
    var alertMessage: String {
        let player = String(self.player.rawValue)
        let context: String
        switch self.step {
        case .singlePlayerStorage:
            context = String(localized: "runtime.wireless.threeDSUpdate.singlePlayerStorage",
                             defaultValue: "无法读取玩家 \(player) 的单人游戏更新配置。", table: "RuntimeAlerts")
        case .wirelessStorage:
            context = String(localized: "runtime.wireless.threeDSUpdate.wirelessStorage",
                             defaultValue: "无法使用玩家 \(player) 的 3DS 联机存储。", table: "RuntimeAlerts")
        case .synchronization:
            context = String(localized: "runtime.wireless.threeDSUpdate.synchronization",
                             defaultValue: "无法同步玩家 \(player) 的 3DS 游戏更新。", table: "RuntimeAlerts")
        }
        return "\(context)\n\(RuntimeAlerts.message(for: self.cause))"
    }
}

extension LocalWirelessSession.LinkError: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .alreadyRunning:
            return String(localized: "runtime.wireless.room.alreadyRunning",
                          defaultValue: "这份联机存档正在使用。请先关闭之前启动的模拟器窗口。", table: "RuntimeAlerts")
        case .helperMissing(let console):
            return String(localized: "runtime.wireless.room.helperMissing",
                          defaultValue: "此安装包缺少 \(console.name) 本机房间组件。", table: "RuntimeAlerts")
        case .engineMissing(let console):
            return String(localized: "runtime.wireless.room.engineMissing",
                          defaultValue: "\(console.name) 联机需要对应的模拟器。", table: "RuntimeAlerts")
        case .invalidProfiles:
            return String(localized: "runtime.wireless.room.invalidProfiles",
                          defaultValue: "无法为两位玩家建立独立的联机存档目录。", table: "RuntimeAlerts")
        case .roomFailed:
            return String(localized: "runtime.wireless.room.roomFailed",
                          defaultValue: "无法启动本机房间。", table: "RuntimeAlerts")
        case .ryubingRelayFailed:
            return String(localized: "runtime.wireless.room.ryubingRelayFailed",
                          defaultValue: "无法在 127.0.0.1:30456 启动 Ryubing 房间。请检查该端口是否已被占用。", table: "RuntimeAlerts")
        case .invalidInstance:
            return String(localized: "runtime.wireless.room.invalidInstance",
                          defaultValue: "模拟器没有启动独立的游戏窗口。", table: "RuntimeAlerts")
        case .clientExited:
            return String(localized: "runtime.wireless.room.clientExited",
                          defaultValue: "模拟器启动后立即退出。请检查模拟器的提示。", table: "RuntimeAlerts")
        case .portableProfiles(let console, let url):
            return String(localized: "runtime.wireless.room.portableProfiles",
                          defaultValue: "\(console.engine.name) 会优先使用旁边的便携目录「\(url.path)」。请使用旁边没有 user 文件夹的应用副本，以便为两位玩家独立保存。", table: "RuntimeAlerts")
        }
    }
}

extension EdenWirelessContentIssue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidProfiles:
            return String(localized: "runtime.wireless.edenContent.invalidProfiles",
                          defaultValue: "Eden 联机配置文件无法安全使用。请检查两位玩家各自的设置目录。", table: "RuntimeAlerts")
        case .missingKeys(let number):
            let player = String(number)
            return String(localized: "runtime.wireless.edenContent.missingKeys",
                          defaultValue: "玩家 \(player) 缺少可读取的 Switch 密钥。请先取消同步并打开联机窗口，在该窗口导入系统资料。", table: "RuntimeAlerts")
        case .portableProfile(let number):
            let player = String(number)
            return String(localized: "runtime.wireless.edenContent.portableProfile",
                          defaultValue: "玩家 \(player) 的联机存储中有优先使用的 Eden 便携目录。请移出该 user 文件夹，保留玩家各自的 XDG 配置。", table: "RuntimeAlerts")
        case .externalStorage(let number?):
            let player = String(number)
            return String(localized: "runtime.wireless.edenContent.externalStorageForPlayer",
                          defaultValue: "玩家 \(player) 的 Eden 存储路径在其联机目录以外。请为该玩家选择联机目录内的存储路径。", table: "RuntimeAlerts")
        case .externalStorage(nil):
            return String(localized: "runtime.wireless.edenContent.externalStorage",
                          defaultValue: "Eden 存储路径在该玩家的联机目录以外。", table: "RuntimeAlerts")
        case .titleMismatch(let number):
            let player = String(number)
            return String(localized: "runtime.wireless.edenContent.titleMismatch",
                          defaultValue: "玩家 \(player) 所选内容与游戏本体的 Title ID 不匹配。请核对游戏库里的 Eden 更新和 DLC。", table: "RuntimeAlerts")
        }
    }
}

extension RyubingWirelessContentOverlay.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidProfiles:
            return String(localized: "runtime.wireless.ryubingContent.invalidProfiles",
                          defaultValue: "无法访问 Ryubing 的联机内容目录。", table: "RuntimeAlerts")
        case .invalidJournal:
            return String(localized: "runtime.wireless.ryubingContent.invalidJournal",
                          defaultValue: "无法恢复 Ryubing 联机前的内容设置。请检查该配对目录中的备份。", table: "RuntimeAlerts")
        case .invalidSettings(let name):
            return String(localized: "runtime.wireless.ryubingContent.invalidSettings",
                          defaultValue: "无法读取 Ryubing 的游戏内容设置「\(name)」。", table: "RuntimeAlerts")
        case .invalidContentPath:
            return String(localized: "runtime.wireless.ryubingContent.invalidContentPath",
                          defaultValue: "Ryubing 游戏内容设置中的路径无效。请重新选择更新或 DLC 文件。", table: "RuntimeAlerts")
        case .missingPackage(let name):
            return String(localized: "runtime.wireless.ryubingContent.missingPackage",
                          defaultValue: "所选的 Ryubing 更新或 DLC 文件「\(name)」当前无法读取。", table: "RuntimeAlerts")
        case .unrelatedPackage(let name):
            return String(localized: "runtime.wireless.ryubingContent.unrelatedPackage",
                          defaultValue: "Ryubing 内容包「\(name)」与本次联机的游戏编号不匹配。", table: "RuntimeAlerts")
        }
    }
}

extension RyubingWirelessProfiles.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidProfiles:
            return String(localized: "runtime.wireless.ryubingProfiles.invalidProfiles",
                          defaultValue: "无法为两位玩家建立独立的 Ryubing 联机资料目录。", table: "RuntimeAlerts")
        case .bundleConfiguration:
            return String(localized: "runtime.wireless.ryubingProfiles.bundleConfiguration",
                          defaultValue: "当前 Ryubing 的应用包内设置优先。请使用游戏库随附的 Ryubing 开启联机。", table: "RuntimeAlerts")
        case .missingDefaults:
            return String(localized: "runtime.wireless.ryubingProfiles.missingDefaults",
                          defaultValue: "找不到 Ryubing 联机的默认设置文件。", table: "RuntimeAlerts")
        case .invalidConfiguration:
            return String(localized: "runtime.wireless.ryubingProfiles.invalidConfiguration",
                          defaultValue: "无法读取联机用的 Ryubing 设置。请在对应的玩家目录中检查 Config.json。", table: "RuntimeAlerts")
        case .unresolvedThreading:
            return String(localized: "runtime.wireless.ryubingProfiles.unresolvedThreading",
                          defaultValue: "无法识别本次游戏的 Title ID，而 Ryubing 联机资料中存在不同的游戏渲染线程设置。", table: "RuntimeAlerts")
        }
    }
}

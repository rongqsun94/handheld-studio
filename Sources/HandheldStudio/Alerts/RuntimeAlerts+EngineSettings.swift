import Foundation
import ModernPlatforms

extension AzaharVulkanResolution.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .titleIDRequired:
            return String(localized: "runtime.azaharResolution.titleIDRequired",
                          defaultValue: "此游戏缺少可验证的 3DS Title ID，无法设置 Azahar 的单游戏分辨率。", table: "RuntimeAlerts")
        case .invalidConfiguration:
            return String(localized: "runtime.azaharResolution.invalidConfiguration",
                          defaultValue: "无法安全更新 Azahar 的单游戏设置。请检查该设置文件及所在目录。", table: "RuntimeAlerts")
        }
    }
}

extension EdenContentError: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .inconsistentTitleIDs:
            return String(localized: "runtime.edenContentSettings.inconsistentTitleIDs",
                          defaultValue: "Eden 的更新和追加内容使用了不同的本体 Title ID。请在游戏库的管理界面核对。", table: "RuntimeAlerts")
        case .reusedPackage(let package):
            return String(localized: "runtime.edenContentSettings.reusedPackage",
                          defaultValue: "「\(package.lastPathComponent)」已用于本体或更新。请选择单独的 DLC 文件。", table: "RuntimeAlerts")
        case .duplicateContent(let id):
            let contentID = String(format: "%016llX", id)
            return String(localized: "runtime.edenContentSettings.duplicateContent",
                          defaultValue: "所选 DLC 文件中有重复内容（\(contentID)）。请停用其中一个文件。", table: "RuntimeAlerts")
        }
    }
}

extension EdenMotionConfigurationIssue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidPort:
            return String(localized: "runtime.edenMotion.invalidPort",
                          defaultValue: "无法为 Eden 启动虚拟体感服务。", table: "RuntimeAlerts")
        case .portableProfile:
            return String(localized: "runtime.edenMotion.portableProfile",
                          defaultValue: "当前 Eden 正在使用便携资料目录。请用常规版 Eden 启动虚拟体感。", table: "RuntimeAlerts")
        }
    }
}

extension RyubingGameGraphics.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .missingProfileConfiguration:
            return String(localized: "runtime.ryubingGraphics.missingProfileConfiguration",
                          defaultValue: "请先打开一次 Ryubing，让它建立设置文件，再选择游戏渲染倍率。", table: "RuntimeAlerts")
        case .invalidProfileConfiguration:
            return String(localized: "runtime.ryubingGraphics.invalidProfileConfiguration",
                          defaultValue: "无法读取 Ryubing 设置文件。请在 Ryubing 中检查并保存设置。", table: "RuntimeAlerts")
        case .bundleConfiguration:
            return String(localized: "runtime.ryubingGraphics.bundleConfiguration",
                          defaultValue: "这个 Ryubing 应用包内的 Config.json 会优先加载。请选择使用数据目录中设置文件的 Ryubing 应用。", table: "RuntimeAlerts")
        case .unresolvedThreadingConfiguration:
            return String(localized: "runtime.ryubingGraphics.unresolvedThreadingConfiguration",
                          defaultValue: "无法识别这个游戏的 Title ID。Ryubing 存在与全局设置不同的游戏线程配置，本次无法安全应用所选分辨率。", table: "RuntimeAlerts")
        }
    }
}

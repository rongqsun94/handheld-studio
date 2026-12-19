import Foundation

extension RuntimeAlerts {
    static func message(for activity: StudioCoordinator.Activity) -> String {
        switch activity {
        case .installing:
            return String(localized: "runtime.studioOperation.installing", defaultValue: "正在安装 3DS 游戏…", table: "RuntimeAlerts")
        case .opening:
            return String(localized: "runtime.studioOperation.opening", defaultValue: "正在启动游戏…", table: "RuntimeAlerts")
        case .closing:
            return String(localized: "runtime.studioOperation.closing", defaultValue: "正在保存并关闭游戏…", table: "RuntimeAlerts")
        case .updatingSaves:
            return String(localized: "runtime.studioOperation.updatingSaves", defaultValue: "正在处理存档…", table: "RuntimeAlerts")
        case .applyingPatch:
            return String(localized: "runtime.studioOperation.applyingPatch", defaultValue: "正在应用卡带补丁…", table: "RuntimeAlerts")
        case .session:
            return String(localized: "runtime.studioOperation.session", defaultValue: "正在处理游戏会话…", table: "RuntimeAlerts")
        }
    }
}

extension StudioCoordinator.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .busy:
            return String(localized: "runtime.studioOperation.busy", defaultValue: "请等待当前游戏操作完成。", table: "RuntimeAlerts")
        case .invalidExternalApplication(let engine):
            return String(localized: "runtime.studioOperation.invalidExternalApplication",
                          defaultValue: "这个应用无法作为 \(engine.name) 打开。", table: "RuntimeAlerts")
        }
    }
}

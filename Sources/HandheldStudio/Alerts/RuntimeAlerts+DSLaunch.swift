import Foundation
import ROMCatalog
import StudioCoreSupport

extension DSBootIssue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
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
}

extension DSNativeLaunchFailure: LocalizableStudioError {
    var alertMessage: String {
        if let bootIssue { return bootIssue.alertMessage }
        return DSNativeLaunchAlerts.message(for: self)
    }
}

import Foundation

extension InputReplay.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .malformed:
            return String(localized: "runtime.inputReplay.malformed",
                          defaultValue: "输入回放文件格式无效。", table: "RuntimeAlerts")
        case .unsupportedVersion:
            return String(localized: "runtime.inputReplay.unsupportedVersion",
                          defaultValue: "此输入回放文件使用了当前应用尚未支持的版本。", table: "RuntimeAlerts")
        case .integrityFailure:
            return String(localized: "runtime.inputReplay.integrityFailure",
                          defaultValue: "输入回放文件的完整性校验失败。", table: "RuntimeAlerts")
        case .invalidIdentity:
            return String(localized: "runtime.inputReplay.invalidIdentity",
                          defaultValue: "输入回放文件的游戏或内核标识无效。", table: "RuntimeAlerts")
        case .invalidState:
            return String(localized: "runtime.inputReplay.invalidState",
                          defaultValue: "起始即时存档无效或超出大小限制。", table: "RuntimeAlerts")
        case .invalidMemory:
            return String(localized: "runtime.inputReplay.invalidMemory",
                          defaultValue: "起始卡带存档或时钟资料无效。", table: "RuntimeAlerts")
        case .empty:
            return String(localized: "runtime.inputReplay.empty",
                          defaultValue: "还没有录到游戏输入。", table: "RuntimeAlerts")
        case .tooLarge:
            return String(localized: "runtime.inputReplay.tooLarge",
                          defaultValue: "输入回放文件超出了大小限制。", table: "RuntimeAlerts")
        }
    }
}

extension InputReplaySessionIssue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .cannotCaptureState:
            return String(localized: "runtime.inputReplay.cannotCaptureState",
                          defaultValue: "内核无法保存回放的起始状态。", table: "RuntimeAlerts")
        case .cannotReadCartridgeSave:
            return String(localized: "runtime.inputReplay.cannotReadCartridgeSave",
                          defaultValue: "无法读取当前的卡带存档。", table: "RuntimeAlerts")
        case .cartridgeSaveMismatch:
            return String(localized: "runtime.inputReplay.cartridgeSaveMismatch",
                          defaultValue: "回放中的卡带存档与当前游戏不匹配。", table: "RuntimeAlerts")
        case .incompatibleRecording:
            return String(localized: "runtime.inputReplay.incompatibleRecording",
                          defaultValue: "此回放需要相同的游戏文件、内核版本和运行设置。", table: "RuntimeAlerts")
        case .unavailable:
            return String(localized: "runtime.inputReplay.unavailable",
                          defaultValue: "当前游戏或运行模式无法使用输入回放。", table: "RuntimeAlerts")
        case .cannotStart:
            return String(localized: "runtime.inputReplay.cannotStart",
                          defaultValue: "内核未能载入回放的起始存档。", table: "RuntimeAlerts")
        case .cannotRecoverProgress:
            return String(localized: "runtime.inputReplay.cannotRecoverProgress",
                          defaultValue: "无法恢复原来的游戏进度。已保留开始回放前的游戏内存档。", table: "RuntimeAlerts")
        case .dsGameNotRunning:
            return String(localized: "runtime.inputReplay.dsGameNotRunning",
                          defaultValue: "DS 游戏未启动。", table: "RuntimeAlerts")
        case .dsSymlink:
            return String(localized: "runtime.inputReplay.dsSymlink",
                          defaultValue: "DS 运行资料包含链接，无法隔离回放。", table: "RuntimeAlerts")
        case .cannotRestoreDSState:
            return String(localized: "runtime.inputReplay.cannotRestoreDSState",
                          defaultValue: "DS 内核未能载入回放的即时存档。", table: "RuntimeAlerts")
        case .cannotRestoreDSMicrophone:
            return String(localized: "runtime.inputReplay.cannotRestoreDSMicrophone",
                          defaultValue: "无法恢复 DS 麦克风音频。", table: "RuntimeAlerts")
        }
    }
}

import Foundation

extension CartridgePatch.Failure: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .incorrectFormat:
            String(localized: "runtime.cartridgePatch.incorrectFormat",
                   defaultValue: "补丁内容与文件扩展名不符。", table: "RuntimeAlerts")
        case .malformed:
            String(localized: "runtime.cartridgePatch.malformed",
                   defaultValue: "补丁内容不完整或包含无效的读写位置。", table: "RuntimeAlerts")
        case .invalidPatchChecksum:
            String(localized: "runtime.cartridgePatch.invalidPatchChecksum",
                   defaultValue: "补丁文件的校验值不符。", table: "RuntimeAlerts")
        case .incorrectSource:
            String(localized: "runtime.cartridgePatch.incorrectSource",
                   defaultValue: "当前游戏文件与补丁要求的原始版本不符。", table: "RuntimeAlerts")
        case .invalidTargetChecksum:
            String(localized: "runtime.cartridgePatch.invalidTargetChecksum",
                   defaultValue: "应用补丁后的校验值不符。", table: "RuntimeAlerts")
        case .outputTooLarge:
            String(localized: "runtime.cartridgePatch.outputTooLarge",
                   defaultValue: "应用补丁后的游戏文件超过此平台支持的大小。", table: "RuntimeAlerts")
        }
    }
}

extension CartridgePatchChecksum.Issue: LocalizableStudioError {
    var alertMessage: String {
        switch self {
        case .invalidHex:
            String(localized: "runtime.cartridgePatch.invalidChecksumHex",
                   defaultValue: "请输入十六进制的 CRC32、MD5、SHA-1 或 SHA-256 校验值。", table: "RuntimeAlerts")
        case .mismatch(let algorithm, let actual):
            String(localized: "runtime.cartridgePatch.checksumMismatch",
                   defaultValue: "原版文件的 \(algorithm.label) 与指定值不符。\n读到的校验值为 \(actual)。", table: "RuntimeAlerts")
        }
    }
}

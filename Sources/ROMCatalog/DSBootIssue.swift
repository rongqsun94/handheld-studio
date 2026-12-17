import Foundation

public enum DSBootIssue: LocalizedError, Sendable {
    case missingSystemFiles
    case unreadableSecureArea

    public init?(coreDiagnostic: String) {
        if coreDiagnostic.contains("The Nintendo DS cartridge secure area could not be decoded.") {
            self = .unreadableSecureArea
        } else if coreDiagnostic.contains("encrypted and needs native NDS BIOS files") {
            self = .missingSystemFiles
        } else {
            return nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingSystemFiles: "这款 DS 游戏需要可用的原机 BIOS 和 DS 模式固件。"
        case .unreadableSecureArea: "无法解读 DS 卡带备份的安全启动区。请核对卡带备份与导入的原机 BIOS。"
        }
    }
}

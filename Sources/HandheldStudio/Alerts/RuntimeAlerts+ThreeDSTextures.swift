import Foundation

extension RuntimeAlerts {
    static func message(for issue: ThreeDSTexturePack.Issue) -> String {
        switch issue {
        case .unsafePath:
            return String(localized: "runtime.threeDSTextures.unsafePath",
                          defaultValue: "材质包目录包含符号链接或无法识别的文件。", table: "RuntimeAlerts")
        case .invalidConfig:
            return String(localized: "runtime.threeDSTextures.invalidConfig",
                          defaultValue: "pack.json 的选项或纹理映射无效。", table: "RuntimeAlerts")
        case .exceedsLimits:
            return String(localized: "runtime.threeDSTextures.exceedsLimits",
                          defaultValue: "材质包的文件大小、数量或目录深度超出限制。", table: "RuntimeAlerts")
        case .invalidImage(let name):
            return String(localized: "runtime.threeDSTextures.invalidImage",
                          defaultValue: "材质包里的文件 \(name) 已损坏或格式不受支持。", table: "RuntimeAlerts")
        case .noTextures:
            return String(localized: "runtime.threeDSTextures.noTextures",
                          defaultValue: "这个目录里没有 Azahar 可以识别的替换材质。请选择包含 tex1_ 文件或 pack.json 映射的材质包。", table: "RuntimeAlerts")
        }
    }
}

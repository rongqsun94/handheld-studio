import Foundation

public enum DSNativeLaunchAlerts {
    // Older SwiftPM accessors only check the app root and the original build directory.
    static let resources = Bundle.main.url(forResource: "HandheldStudio_StudioCoreSupport", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? Bundle.module

    public static func message(for failure: DSNativeLaunchFailure) -> String {
        message(for: failure, in: resources)
    }

    static func message(for failure: DSNativeLaunchFailure, in bundle: Bundle) -> String {
        let table = "DSNativeLaunchAlerts"
        let fallback = failure.legacyDiagnostic.isEmpty
            ? String(localized: "runtime.dsLaunch.failed", defaultValue: "无法启动 DS 会话。", table: table, bundle: bundle)
            : failure.legacyDiagnostic
        let key = "runtime.dsLaunch.reason.\(failure.reason.rawValue)"
        var message = bundle.localizedString(forKey: key, value: fallback, table: table)
        if let detail = failure.coreDetail, detail != message { message += "\n\(detail)" }
        if let scale = failure.rendererScale {
            message += "\n" + String(localized: "runtime.dsLaunch.scale",
                                     defaultValue: "请求的分辨率为 \(String(scale))×。", table: table, bundle: bundle)
        }
        if let code = failure.systemError {
            let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription
            message += "\n" + String(localized: "runtime.dsLaunch.posix",
                                     defaultValue: "系统错误 \(String(code))。\(cause)", table: table, bundle: bundle)
        }
        return message
    }
}

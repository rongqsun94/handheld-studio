import Foundation
import StudioCoreSupport

protocol LocalizableStudioError: Error {
    var alertMessage: String { get }
}

enum RuntimeAlerts {
    static func message(for error: any Error) -> String {
        (error as? any LocalizableStudioError)?.alertMessage ?? error.localizedDescription
    }

    static func audioUnavailable(_ error: Error) -> String {
        let detail: String
        switch error as? AudioOutputError {
        case .invalidFormat?:
            detail = String(localized: "runtime.audio.invalidFormat", defaultValue: "无法初始化声音。", table: "RuntimeAlerts")
        case .bufferUnavailable?:
            detail = String(localized: "runtime.audio.bufferUnavailable", defaultValue: "无法分配声音缓冲区。", table: "RuntimeAlerts")
        case nil:
            detail = error.localizedDescription
        }
        return String(localized: "runtime.audio.unavailable", defaultValue: "声音暂不可用：\(detail)", table: "RuntimeAlerts")
    }
}

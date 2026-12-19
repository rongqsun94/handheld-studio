import Foundation

extension RuntimeAlerts {
    static func message(for issue: GameplayCaptureIssue) -> String {
        switch issue {
        case .noVisibleFrame:
            return String(localized: "runtime.capture.noVisibleFrame",
                          defaultValue: "当前没有可保存的画面。请等游戏画面显示后再试。", table: "RuntimeAlerts")
        case .recordingInProgress:
            return String(localized: "runtime.capture.recordingInProgress",
                          defaultValue: "请先停止当前录像，或等待上一次录像保存完成。", table: "RuntimeAlerts")
        case .recordingUnavailableDuringReplay:
            return String(localized: "runtime.capture.recordingUnavailableDuringReplay",
                          defaultValue: "请先结束输入录制或回放，再开始录像。", table: "RuntimeAlerts")
        case .invalidDestination(let output, let destination):
            return String(localized: "runtime.capture.invalidDestination",
                          defaultValue: "无法将 \(output.rawValue) 保存到「\(destination.lastPathComponent)」。请选择本机文件。",
                          table: "RuntimeAlerts")
        case .invalidFormat(let output):
            return String(localized: "runtime.capture.invalidFormat",
                          defaultValue: "此游戏的输出格式不支持录制为 \(output.rawValue)。", table: "RuntimeAlerts")
        case .stagingFailed(let output, let destination, let cause):
            let message = String(localized: "runtime.capture.stagingFailed",
                                 defaultValue: "无法准备 \(output.rawValue) 临时文件。请检查「\(destination.lastPathComponent)」所在的目录。",
                                 table: "RuntimeAlerts")
            return captureDetails(message, cause: cause)
        case .startupFailed(let output, let cause):
            let message = String(localized: "runtime.capture.startupFailed",
                                 defaultValue: "无法启动 \(output.rawValue) 录制。", table: "RuntimeAlerts")
            return captureDetails(message, cause: cause)
        case .encodingFailed(let output, let cause):
            let message = String(localized: "runtime.capture.encodingFailed",
                                 defaultValue: "无法编码 \(output.rawValue) 文件。", table: "RuntimeAlerts")
            return captureDetails(message, cause: cause)
        case .encoderBusy(let output):
            return String(localized: "runtime.capture.encoderBusy",
                          defaultValue: "\(output.rawValue) 编码器无法跟上游戏速度。", table: "RuntimeAlerts")
        case .emptyRecording(let output):
            return String(localized: "runtime.capture.emptyRecording",
                          defaultValue: "\(output.rawValue) 录像没有录到游戏画面。", table: "RuntimeAlerts")
        case .alreadyFinished(let output):
            return String(localized: "runtime.capture.alreadyFinished",
                          defaultValue: "此 \(output.rawValue) 录像已结束。", table: "RuntimeAlerts")
        case .finalizationFailed(let output, let cause):
            let message = String(localized: "runtime.capture.finalizationFailed",
                                 defaultValue: "无法完成 \(output.rawValue) 录像文件。", table: "RuntimeAlerts")
            return captureDetails(message, cause: cause)
        case .publicationFailed(let output, let destination, let cause):
            let message = String(localized: "runtime.capture.publicationFailed",
                                 defaultValue: "无法将 \(output.rawValue) 保存到「\(destination.lastPathComponent)」。", table: "RuntimeAlerts")
            return captureDetails(message, cause: cause)
        }
    }

    private static func captureDetails(_ message: String, cause: (any Error)?) -> String {
        guard let cause else { return message }
        let underlying = cause as NSError
        let description = underlying.localizedDescription
        if let reason = underlying.localizedFailureReason, !reason.isEmpty, !description.contains(reason) {
            return [message, description, reason].joined(separator: "\n")
        }
        return [message, description].joined(separator: "\n")
    }
}

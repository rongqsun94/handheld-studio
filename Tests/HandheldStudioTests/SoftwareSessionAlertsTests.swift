import Foundation
import Testing
@testable import HandheldStudio
@testable import StudioCoreSupport

@Test
func softwareSessionAlertsDispatchNewPresentersAndKeepSystemErrors() {
    struct PresentedFailure: LocalizableStudioError {
        let alertMessage: String
    }

    let presentation = "Could not write progress for this cartridge."
    let appIssue: any Error = PresentedFailure(alertMessage: presentation)
    let systemIssue: any Error = POSIXError(.ENOSPC)
    #expect(RuntimeAlerts.message(for: appIssue) == presentation)
    #expect(RuntimeAlerts.message(for: systemIssue) == systemIssue.localizedDescription)
}

@Test
func softwareSessionAlertsKeepNativeDiagnosticsAndLocalizeMissingDetails() {
    let diagnostic = "Backend stopped at 100% %@"
    let failure = CoreFrameExecution.Failure(diagnostic: diagnostic)
    let halted: any Error = SoftwareEmulationError.halted(failure)
    #expect(!(halted is LocalizedError))
    #expect(RuntimeAlerts.message(for: halted) == diagnostic)
    for missing in [nil, ""] as [String?] {
        let failure = CoreFrameExecution.Failure(diagnostic: missing)
        #expect(RuntimeAlerts.message(for: SoftwareEmulationError.halted(failure)) == "游戏已停止运行。")
    }

    let launch = SoftwareEmulationError.launchFailed(diagnostic, needsDSSystemFiles: true)
    #expect(RuntimeAlerts.message(for: launch) ==
            "\(diagnostic)\n可在游戏库的「DS 系统资料」中导入自己的 BIOS 和固件备份。")
    #expect(RuntimeAlerts.message(for: SoftwareEmulationError.launchFailed("", needsDSSystemFiles: false)) == "无法启动游戏。")
}

@Test
func softwareSessionAlertsPreserveTheBatteryFilenameAndCheatIssue() {
    let filename = "存档 100% %@.sav"
    let battery: any Error = SoftwareEmulationError.incompatibleBattery(filename)
    let cheat: any Error = SoftwareEmulationError.cheatApplicationFailed
    #expect(RuntimeAlerts.message(for: battery) == "游戏内存档 \(filename) 与当前核心不兼容，已保留原文件。")
    #expect(RuntimeAlerts.message(for: cheat) == "模拟器未能应用金手指。")
    let name = "RAM 100% %@"
    let invalid: any Error = MacCheatTransaction.Issue.invalidCode(name)
    let rejected: any Error = MacCheatTransaction.Issue.rejected(name)
    #expect(RuntimeAlerts.message(for: invalid) == "请检查「\(name)」的代码格式。")
    #expect(RuntimeAlerts.cheatRollbackMessage(for: rejected).contains("内核无法设置「\(name)」。"))
}

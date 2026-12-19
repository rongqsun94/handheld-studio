import Foundation
import ROMCatalog
import StudioCoreSupport
import Testing
@testable import HandheldStudio
@testable import ModernPlatforms

@Suite
struct ModernLaunchAlertsTests {
    @Test @MainActor
    func macLaunchPreflightKeepsFailuresTypedBeforeOpeningTheCore() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-launch-alerts-\(UUID())")
        let paths = StudioPaths(data: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runtime = Runtime(paths: paths)
        defer { runtime.terminate() }
        let gba = Game(id: UUID(), url: directory.appending(path: "first.gba"), platform: .gba)
        let gb = Game(id: UUID(), url: directory.appending(path: "second.gb"), platform: .gb)
        let secondGB = Game(id: UUID(), url: directory.appending(path: "third.gb"), platform: .gb)
        let cable = CableLinkRequest(opponent: gb, firstSave: nil, secondSave: nil)
        let infrared = CableLinkRequest(opponent: secondGB, firstSave: nil, secondSave: nil, infraredOnly: true)

        await #expect(throws: MacLaunchError.incompatibleLinkCable) {
            try await runtime.openInBackground(gba, link: cable)
        }
        await #expect(throws: MacLaunchError.infraredRequiresGameBoyColor) {
            try await runtime.openInBackground(gb, link: infrared)
        }
        await #expect(throws: MacLaunchError.printerRequiresGameBoy) {
            try await runtime.openInBackground(gba, printer: true)
        }
        #expect(runtime.game == nil && !runtime.isGameTransitionInProgress)
        #expect(!FileManager.default.fileExists(atPath: paths.system.path))
    }

    @Test
    func presentsTypedMacLaunchDetailsAndMissingCoreName() {
        let name = "test-core 100% %@ \(UUID()).dylib"
        do {
            _ = try StudioPaths().core(name)
            Issue.record("The synthetic library should be absent from every core directory")
        } catch {
            #expect(error as? MacLaunchError == .missingCore(name: name))
            #expect(!(error is LocalizedError))
            #expect(RuntimeAlerts.message(for: error) == "缺少模拟核心「\(name)」。请下载完整版 Handheld Studio 并重新安装。")
        }
        #expect(throws: MacLaunchError.missingDSAccessoryCore) {
            try DSAccessoryCores(candidates: []).require(.downloadPlay)
        }
        let failures: [(any Error, String)] = [
            (MacLaunchError.incompatibleLinkCable, "请选择支持同一种联机线的两款游戏。"),
            (MacLaunchError.invalidEReaderOpponent, "请选择一台支持联机线的 e-Reader 作为玩家 2。"),
            (MacLaunchError.installedThreeDSProgramMismatch, "已安装的 3DS 程序校验失败。原有游戏进度已保留。"),
            (MacLaunchError.pocketWalkerConnectionFailed, "无法建立卡带与 Pokéwalker 的红外连接。"),
            (MacLaunchError.missingDSAccessoryCore, "当前安装缺少支持所选 DS 模式的 melonDS 内核。请下载完整版 Handheld Studio 并重新安装。"),
        ]
        for (failure, expected) in failures {
            #expect(RuntimeAlerts.message(for: failure) == expected)
        }
    }

    @Test
    func presentsStructuredLaunchErrorsWithTheirOriginalDetails() {
        let fileError: Error = ModernLaunchError.fileNotReadable(URL(fileURLWithPath: "/games/测试 100%.zcci"))
        #expect(!(fileError is LocalizedError))
        #expect(RuntimeAlerts.message(for: fileError) == "无法读取游戏文件「测试 100%.zcci」。")

        let exitError: Error = ModernLaunchError.emulatorExited(.eden, -37)
        #expect(RuntimeAlerts.message(for: exitError) == "Eden 启动后立刻退出（代码 -37）。请直接打开模拟器检查其提示。")
    }

    @Test
    func presentsDSBootFailuresThroughTheGenericAlertBoundary() {
        let missing: any Error = DSBootIssue.missingSystemFiles
        let unreadable: any Error = DSBootIssue.unreadableSecureArea

        #expect(RuntimeAlerts.message(for: missing) == "这款 DS 游戏需要可用的原机 BIOS 和 DS 模式固件。")
        #expect(RuntimeAlerts.message(for: unreadable) == "无法解读 DS 卡带备份的安全启动区。请核对卡带备份与导入的原机 BIOS。")
    }

    @Test
    func preservesTheGameTitleAndDistinguishesSignalsFromExitCodes() {
        let signaled = ModernLaunchError.switchEngineFailed(.ryubing, status: 6, signaled: true)
        let exited = ModernLaunchError.switchEngineFailed(.ryubing, status: 37, signaled: false)
        #expect(RuntimeAlerts.externalGameClosed("测试游戏", failure: signaled) == "「测试游戏」已关闭。\nRyubing 意外退出（系统信号 6）。")
        #expect(RuntimeAlerts.externalGameClosed("测试游戏", failure: exited) == "「测试游戏」已关闭。\nRyubing 意外退出（退出代码 37）。")
    }

    @Test
    func preservesExistingDiagnosticsForOtherErrorFamilies() {
        let error = NSError(domain: "TestProcessLaunch", code: 1, userInfo: [NSLocalizedDescriptionKey: "Application unavailable"])
        #expect(RuntimeAlerts.message(for: error) == "Application unavailable")
    }

    @Test
    func presentsEachSwitchUpdateValidationFailure() {
        let issues: [(any Error, String)] = [
            (SwitchUpdateValidation.Issue.wrongBaseTitle, "填写的 Title ID 与游戏本体不符。请核对本体编号。"),
            (SwitchUpdateValidation.Issue.baseGame, "此文件是游戏本体。请选择这个游戏的更新包。"),
            (SwitchUpdateValidation.Issue.addOnOnly, "此文件只包含 DLC。请通过「管理 Switch DLC」导入。"),
            (SwitchUpdateValidation.Issue.wrongUpdateTitle, "此更新包属于其他游戏。请选择与当前本体 Title ID 匹配的更新。"),
            (SwitchUpdateValidation.Issue.missingUpdate, "此文件没有可识别的游戏更新。请选择这个游戏的更新包。")
        ]
        for (issue, expected) in issues {
            #expect(!(issue is LocalizedError))
            #expect(RuntimeAlerts.message(for: issue) == expected)
        }
    }

    @Test
    func presentsArchiveDetailsWithoutFlatteningStructuredCauses() {
        let filename = "备份 100% %@.nsz"
        let cause: any Error = SwitchCompressedArchive.NCZIssue.invalidStream
        let wrapped: any Error = ROMArchiveImport.Issue.archive(kind: .switchCompressed, filename: filename, underlying: cause)
        #expect(!(cause is LocalizedError))
        #expect(RuntimeAlerts.message(for: wrapped) == "无法导入Switch 压缩备份「\(filename)」。NCZ 的压缩数据损坏或展开尺寸不符。")

        let split: any Error = SwitchSplitBackup.Issue.missing("01")
        #expect(RuntimeAlerts.message(for: split) == "缺少游戏分卷「01」。请将同组分卷放在一起。")

        let zip: any Error = ROMArchiveImport.Issue.unreadableZIP(detail: "unexpected 100% %@")
        #expect(RuntimeAlerts.message(for: zip) == "ZIP 文件无法读取（unexpected 100% %@）。")
    }

    @Test
    func presentsStructuredStorageAndEngineConfigurationErrors() {
        let package = URL(fileURLWithPath: "/Games/Choice 100% %@.nsp")
        let issues: [(any Error, String)] = [
            (AzaharSDCard.Issue.invalidCard, "请选择 Azahar 的 SDMC 目录，其中包含 Nintendo 3DS 文件夹。"),
            (ThreeDSUpdateStore.Issue.busy, "此游戏的更新配置正在写入。"),
            (DSSystemImages.Issue.changedImage(.bios9), "DS 系统文件「bios9.bin」已失效。请重新导入此文件。"),
            (DSWorkingImages.Issue.invalidDirectory, "无法访问 DS 系统资料的工作目录。"),
            (DSWorkingImages.Issue.invalidImage(.firmware), "无法使用 DS 系统资料的工作文件 firmware.bin。"),
            (AzaharVulkanResolution.Issue.titleIDRequired, "此游戏缺少可验证的 3DS Title ID，无法设置 Azahar 的单游戏分辨率。"),
            (EdenContentError.reusedPackage(package), "「Choice 100% %@.nsp」已用于本体或更新。请选择单独的 DLC 文件。"),
            (EdenContentError.duplicateContent(0x0100000012AB3001), "所选 DLC 文件中有重复内容（0100000012AB3001）。请停用其中一个文件。"),
            (EdenMotionConfigurationIssue.invalidPort, "无法为 Eden 启动虚拟体感服务。"),
            (RyubingGameGraphics.Issue.invalidProfileConfiguration, "无法读取 Ryubing 设置文件。请在 Ryubing 中检查并保存设置。")
        ]
        for (issue, expected) in issues {
            #expect(!(issue is LocalizedError))
            #expect(RuntimeAlerts.message(for: issue) == expected)
        }
    }

    @Test
    func preservesTheWirelessPlayerAndProfileDiagnostics() {
        let portable = URL(fileURLWithPath: "/Profiles/Player 1 100% %@/user")
        let issues: [(any Error, String)] = [
            (LocalWirelessSession.LinkError.portableProfiles(.switchConsole, portable),
             "Eden 会优先使用旁边的便携目录「\(portable.path)」。请使用旁边没有 user 文件夹的应用副本，以便为两位玩家独立保存。"),
            (EdenWirelessContentIssue.missingKeys(2), "玩家 2 缺少可读取的 Switch 密钥。请先取消同步并打开联机窗口，在该窗口导入系统资料。"),
            (EdenWirelessContentIssue.externalStorage(1), "玩家 1 的 Eden 存储路径在其联机目录以外。请为该玩家选择联机目录内的存储路径。"),
            (EdenWirelessContentIssue.externalStorage(nil), "Eden 存储路径在该玩家的联机目录以外。"),
            (RyubingWirelessContentOverlay.Issue.invalidContentPath, "Ryubing 游戏内容设置中的路径无效。请重新选择更新或 DLC 文件。"),
            (RyubingWirelessProfiles.Issue.invalidConfiguration, "无法读取联机用的 Ryubing 设置。请在对应的玩家目录中检查 Config.json。")
        ]
        for (issue, expected) in issues {
            #expect(!(issue is LocalizedError))
            #expect(RuntimeAlerts.message(for: issue) == expected)
        }
    }

    @Test
    func presentsThreeDSWirelessUpdatePhasesAndPreservesTheirCauses() {
        let storage: any Error = ThreeDSWirelessUpdates.Failure(player: .second, step: .wirelessStorage,
                                                                 cause: AzaharSDCard.Issue.sharedWirelessStorage)
        #expect(!(storage is LocalizedError))
        #expect(RuntimeAlerts.message(for: storage) == "无法使用玩家 2 的 3DS 联机存储。\n" +
                RuntimeAlerts.message(for: AzaharSDCard.Issue.sharedWirelessStorage))
        let busy: any Error = ThreeDSWirelessUpdates.Failure(player: .second, step: .synchronization,
                                                              cause: ThreeDSUpdateStore.Issue.busy)
        #expect(RuntimeAlerts.message(for: busy) == "无法同步玩家 2 的 3DS 游戏更新。\n此游戏的更新配置正在写入。")
        let diagnostic = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "SD path 100% %@"])
        let solo: any Error = ThreeDSWirelessUpdates.Failure(player: .first, step: .singlePlayerStorage, cause: diagnostic)
        #expect(RuntimeAlerts.message(for: solo) == "无法读取玩家 1 的单人游戏更新配置。\nSD path 100% %@")
        #expect(RuntimeAlerts.wirelessThreeDSUpdateLabel(.baseGame) == "本体")
        #expect(RuntimeAlerts.wirelessThreeDSUpdateLabel(.installed(version: nil)) == "已安装的更新")
        #expect(RuntimeAlerts.wirelessThreeDSUpdateLabel(.installed(version: 1042)) == "更新包 TMD 1042")
    }

    @Test
    func presentsIndependentSwitchWirelessContentChoices() {
        let unchangedUpdate = WirelessContentSelection(update: nil, dlc: .disabled)
        #expect(RuntimeAlerts.wirelessSwitchContentLabel(unchangedUpdate) == "禁用 DLC")
        let disabledUpdate = WirelessContentSelection(update: .disabled, dlc: .packages(2))
        #expect(RuntimeAlerts.wirelessSwitchContentLabel(disabledUpdate) == "本体（禁用更新） · DLC 包 × 2")
        let package = WirelessContentSelection(update: .package("Patch 100%.nsp"), dlc: .entries(1))
        #expect(RuntimeAlerts.wirelessSwitchContentLabel(package) == "Patch 100%.nsp · DLC 1 项")
        let base = WirelessContentSelection(update: .baseGame, dlc: .entries(0))
        #expect(RuntimeAlerts.wirelessSwitchContentLabel(base) == "本体 · DLC 0 项")
    }
}

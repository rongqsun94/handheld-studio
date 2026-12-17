import AppKit
import Darwin
import Foundation
import ROMCatalog

public enum ModernPlatform: String, CaseIterable, Sendable {
    case nintendoDS
    case nintendo3DS
    case nintendoSwitch

    public static func detect(_ url: URL) -> Self? {
        let fileExtension = url.pathExtension.lowercased()
        return allCases.first { $0.fileExtensions.contains(fileExtension) }
    }

    public var displayName: String {
        switch self {
        case .nintendoDS: "Nintendo DS"
        case .nintendo3DS: "Nintendo 3DS"
        case .nintendoSwitch: "Nintendo Switch"
        }
    }

    public var defaultEngine: ModernEngine {
        switch self {
        case .nintendoDS: .melonDS
        case .nintendo3DS: .azahar
        case .nintendoSwitch: .eden
        }
    }

    public var fileExtensions: Set<String> {
        switch self {
        case .nintendoDS: ["nds"]
        case .nintendo3DS: ThreeDSFile.extensions
        case .nintendoSwitch: ["nca", "nro", "nso", "nsp", "xci"]
        }
    }

}

public enum ModernEngine: String, CaseIterable, Codable, Sendable {
    case melonDS, azahar, eden, ryubing

    public static let switchEngines: [Self] = [.eden, .ryubing]

    public var platform: ModernPlatform {
        switch self {
        case .melonDS: .nintendoDS
        case .azahar: .nintendo3DS
        case .eden, .ryubing: .nintendoSwitch
        }
    }

    public var name: String {
        switch self {
        case .melonDS: "melonDS"
        case .azahar: "Azahar"
        case .eden: "Eden"
        case .ryubing: "Ryubing"
        }
    }

    fileprivate var executableName: String {
        switch self {
        case .melonDS: "melonDS"
        case .azahar: "azahar"
        case .eden: "eden"
        case .ryubing: "Ryujinx"
        }
    }

    fileprivate var environmentAppKey: String {
        switch self {
        case .melonDS: "HANDHELD_STUDIO_MELONDS_APP"
        case .azahar: "HANDHELD_STUDIO_AZAHAR_APP"
        case .eden: "HANDHELD_STUDIO_EDEN_APP"
        case .ryubing: "HANDHELD_STUDIO_RYUBING_APP"
        }
    }
}

public enum SwitchRenderScale: Int, CaseIterable, Codable, Sendable {
    case native = 1, double, triple, quadruple
}

public enum ModernLaunchError: LocalizedError, Sendable {
    case fileNotReadable(URL)
    case unsupportedFormat(ModernPlatform)
    case packageRequiresInstallation
    case invalidCompressedThreeDSImage
    case encryptedCompressedThreeDSImage
    case emulatorNotFound(ModernEngine)
    case emulatorAlreadyRunning(ModernEngine)
    case emulatorExited(ModernEngine, Int32)
    case switchEngineFailed(ModernEngine, status: Int32, signaled: Bool)
    case azaharCompatibilityMissing
    case azaharProfileConflict
    case azaharUpdateInProgress
    case azaharUpdateEngineRunning
    case switchSaveTransferInProgress
    case switchEngineRunning
    case switchUpdateInProgress
    case ryubingUpdateEngineRunning
    case edenPortableUpdate
    case edenPortableGraphics
    case edenUpdateConfigurationInvalid
    case switchUpdateInvalid

    public var errorDescription: String? {
        switch self {
        case .fileNotReadable(let url):
            "无法读取游戏文件「\(url.lastPathComponent)」。"
        case .unsupportedFormat(let platform):
            "这个文件不是 \(platform.displayName) 支持的游戏格式。"
        case .packageRequiresInstallation:
            "请在 Azahar 中安装 CIA 或 ZCIA 软件包，再从 Azahar 的游戏列表启动。"
        case .invalidCompressedThreeDSImage:
            "无法启动压缩的 3DS 游戏。请检查文件是否完整，并确认其中是可执行的卡带或自制游戏。"
        case .encryptedCompressedThreeDSImage:
            "当前 Azahar 需要已解密的 3DS 游戏备份。"
        case .emulatorNotFound(let engine):
            "请安装 \(engine.name)，或选择对应的 .app 文件。"
        case .emulatorAlreadyRunning(let engine):
            "\(engine.name) 已在运行。退出它后可从这里启动另一款游戏。"
        case .emulatorExited(let engine, let status):
            "\(engine.name) 启动后立刻退出（代码 \(status)）。请直接打开模拟器检查其提示。"
        case .switchEngineFailed(let engine, let status, let signaled):
            if signaled {
                "\(engine.name) 意外退出（系统信号 \(status)）。"
            } else {
                "\(engine.name) 意外退出（退出代码 \(status)）。"
            }
        case .azaharCompatibilityMissing:
            "兼容模式需要 Engines 目录下的 \(AzaharCompatibility.bundleName)。可在游戏的启动方式菜单中切换版本。"
        case .azaharProfileConflict:
            "无法为兼容版 Azahar 建立独立资料目录。请检查目录链接及应用旁的便携 user 文件夹。"
        case .azaharUpdateInProgress:
            "正在写入 3DS 资料。完成后就可以启动游戏。"
        case .azaharUpdateEngineRunning:
            "请退出正在运行的 3DS 游戏和 Azahar，再更改更新。"
        case .switchSaveTransferInProgress:
            "Switch 存档正在复制。请等复制完成后启动。"
        case .switchEngineRunning:
            "请退出 Eden、Ryubing 和 Switch 联机会话，再复制存档。"
        case .switchUpdateInProgress:
            "正在保存 Switch 游戏内容设置。请稍后启动。"
        case .ryubingUpdateEngineRunning:
            "请退出 Ryubing，再保存游戏内容设置。"
        case .edenPortableUpdate:
            "请在便携版 Eden 的 Add-Ons 中选择更新或 DLC。"
        case .edenPortableGraphics:
            "便携版 Eden 使用自己的画质设置。可在游戏的 Eden 属性中修改，或在工作台选择「沿用模拟器」。"
        case .edenUpdateConfigurationInvalid:
            "无法为本次 Eden 启动准备游戏内容配置。"
        case .switchUpdateInvalid:
            "无法读取这个更新包。请选择含 NCA 的完整 NSP 或 XCI。"
        }
    }
}

public enum ModernLauncher {
    @MainActor private static var processes: [ModernEngine: Process] = [:]
    @MainActor private static var edenMotionProcess: Process?
    @MainActor private static var launching: Set<ModernEngine> = []
    @MainActor private(set) static var switchProfileWrite: ModernLaunchError?
    @MainActor public private(set) static var azaharUpdateInProgress = false
    @MainActor public static var edenMotionIsRunning: Bool { edenMotionProcess?.isRunning == true }

    @MainActor private final class SwitchExitObserver {
        var report: (@MainActor (ModernLaunchError) -> Void)?
    }

    @MainActor public static func withAzaharClosed<Value: Sendable>(
        using application: URL?, updating operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        guard !azaharUpdateInProgress else { throw ModernLaunchError.azaharUpdateInProgress }
        guard !azaharIsRunning(using: application) else { throw ModernLaunchError.azaharUpdateEngineRunning }
        azaharUpdateInProgress = true
        defer { azaharUpdateInProgress = false }
        return try await Task.detached(operation: operation).value
    }

    @MainActor public static func withSwitchEnginesClosed<Value: Sendable>(
        eden: URL?, ryubing: URL?, copying operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        if let switchProfileWrite { throw switchProfileWrite }
        let activeRoom = LocalWirelessSession.isInUse(on: .switchConsole) || LocalWirelessSession.isInUse(on: .switchRyubing)
        let activeEngine = ModernEngine.switchEngines.contains { engine in
            switchEngineIsRunning(engine, using: engine == .eden ? eden : ryubing)
        }
        guard !activeRoom, !activeEngine else { throw ModernLaunchError.switchEngineRunning }
        switchProfileWrite = .switchSaveTransferInProgress
        defer { switchProfileWrite = nil }
        return try await Task.detached(operation: operation).value
    }

    @MainActor public static func withRyubingClosed<Value: Sendable>(
        using application: URL?, saving operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        if let switchProfileWrite { throw switchProfileWrite }
        guard !switchEngineIsRunning(.ryubing, using: application) else { throw ModernLaunchError.ryubingUpdateEngineRunning }
        switchProfileWrite = .switchUpdateInProgress
        defer { switchProfileWrite = nil }
        return try await Task.detached(operation: operation).value
    }

    @MainActor private static func switchEngineIsRunning(_ engine: ModernEngine, using application: URL?) -> Bool {
        let app = installedApplication(for: engine, override: application)
        return launching.contains(engine) || processes[engine]?.isRunning == true ||
            (app.flatMap { runningApplication(engine, source: $0) } != nil)
    }

    @MainActor public static func azaharIsRunning(using application: URL? = nil) -> Bool {
        let configuredID = installedApplication(for: .azahar, override: application)
            .flatMap { Bundle(url: $0)?.bundleIdentifier }
        return launching.contains(.azahar) || LocalWirelessSession.isInUse(on: .threeDS) ||
            NSWorkspace.shared.runningApplications.contains { process in
                guard !process.isTerminated else { return false }
                return process.executableURL?.lastPathComponent == ModernEngine.azahar.executableName ||
                    (configuredID != nil && configuredID == process.bundleIdentifier)
            }
    }

    public static func installedApplication(for platform: ModernPlatform, override: URL? = nil) -> URL? {
        installedApplication(for: platform.defaultEngine, override: override)
    }

    public static func installedApplication(for engine: ModernEngine, override: URL? = nil) -> URL? {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let userApps = files.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory)
        let systemApps = URL(fileURLWithPath: "/Applications", isDirectory: true)
        return installedApplication(for: engine, override: override, studioBundle: Bundle.main.bundleURL,
                                    environment: ProcessInfo.processInfo.environment, applicationSupport: support,
                                    applicationFolders: [userApps, systemApps])
    }

    static func installedApplication(for engine: ModernEngine, override: URL? = nil, studioBundle: URL,
                                     environment: [String: String], applicationSupport: URL?,
                                     applicationFolders: [URL],
                                     host: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL? {
        if let override {
            return executable(in: override, for: engine) == nil ? nil : override.standardizedFileURL
        }

        if let path = environment[engine.environmentAppKey], !path.isEmpty {
            let application = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
            return executable(in: application, for: engine) == nil ? nil : application.standardizedFileURL
        }

        let engineFolder = applicationSupport?.appending(path: "Handheld Studio/Engines", directoryHint: .isDirectory)
        let bundledFolders = BundledEngineCache.engineFolders(in: studioBundle)
        let searchFolders = [engineFolder].compactMap { $0 } + bundledFolders + applicationFolders

        // Use the engine's known bundle names so launch does not need to list the parent folder.
        let names = engine == .eden ? [engine.executableName, engine.name] : [engine.name, engine.executableName]
        for directory in searchFolders {
            for name in names {
                let application = directory.appending(path: "\(name).app", directoryHint: .isDirectory)
                guard executable(in: application, for: engine) != nil else { continue }
                // The compatible build stays beside its fallback so both use the same profile and working directory.
                if engine == .eden, bundledFolders.contains(directory),
                   let fixed = SwitchSystemProfile.bundledEdenExitFix(in: directory, host: host) {
                    return fixed
                }
                return application
            }
        }

        return nil
    }

    public static func edenGraphicsApplication() -> URL? {
        edenGraphicsApplication(in: Bundle.main.bundleURL)
    }

    static func edenGraphicsApplication(in studioBundle: URL,
                                        host: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL? {
        BundledEngineCache.engineFolders(in: studioBundle).lazy.compactMap {
            SwitchSystemProfile.bundledEdenGraphics(in: $0, host: host)
        }.first
    }

    public static func launchArguments(for game: URL, platform: ModernPlatform) throws -> [String] {
        try launchArguments(for: game, engine: platform.defaultEngine)
    }

    public static func launchArguments(for game: URL, engine: ModernEngine, profile: URL? = nil,
                                       switchRenderScale: SwitchRenderScale? = nil) throws -> [String] {
        if ModernPlatform.detect(game) != engine.platform {
            // Installed 3DS programs use .app; expose them as launch targets only after inspecting the file.
            guard engine == .azahar, game.pathExtension.lowercased() == "app",
                  let installed = ThreeDSGameInspection.inspect(game),
                  installed.format == .ncch, installed.status == .clearExecutable else {
                throw ModernLaunchError.unsupportedFormat(engine.platform)
            }
        }
        if engine == .azahar { try checkThreeDSLaunch(game) }

        let path = game.standardizedFileURL.path
        switch engine {
        case .melonDS, .azahar: return [path]
        case .eden: return ["-g", path]
        case .ryubing:
            var arguments: [String] = []
            if SwitchStandaloneProgram.usesGameWindow(game) {
                // Ryubing's game window can start a self-contained program without the full GUI's first-run checks.
                arguments += ["--no-gui", "--use-main-config"]
                if let profile,
                   !FileManager.default.fileExists(atPath: profile.appending(path: "system/Profiles.json").path) {
                    arguments += ["--profile", "RyuPlayer"]
                }
                if let switchRenderScale {
                    arguments += ["--resolution-scale", String(switchRenderScale.rawValue)]
                }
            }
            if let profile { arguments += ["--root-data-dir", profile.standardizedFileURL.path] }
            return arguments + [path]
        }
    }

    public static func checkThreeDSLaunch(_ game: URL) throws {
        if ThreeDSFile.requiresInstallation(game) { throw ModernLaunchError.packageRequiresInstallation }
        guard ThreeDSFile.isCompressedImage(game) else { return }
        switch ThreeDSGameInspection.inspect(game)?.status {
        case .clearExecutable: return
        case .encryptedExecutable: throw ModernLaunchError.encryptedCompressedThreeDSImage
        default: throw ModernLaunchError.invalidCompressedThreeDSImage
        }
    }

    @MainActor public static func launch(
        _ game: URL,
        on engine: ModernEngine,
        using application: URL? = nil,
        ryubingHomebrewProfile: URL? = nil,
        azaharCompatibilityProfile: URL? = nil,
        azaharVulkanResolution: AzaharVulkanResolution? = nil,
        edenGameUpdate: EdenGameUpdate? = nil,
        edenGameDLC: EdenGameDLC? = nil,
        edenMotion: EdenMotionSettings? = nil,
        switchRenderScale: SwitchRenderScale? = nil,
        switchTitleIDHint: String? = nil,
        onSwitchFailure: (@MainActor (ModernLaunchError) -> Void)? = nil
    ) async throws {
        if engine.platform == .nintendoSwitch, let switchProfileWrite { throw switchProfileWrite }
        if engine == .azahar, azaharUpdateInProgress { throw ModernLaunchError.azaharUpdateInProgress }
        let startedAccess = game.startAccessingSecurityScopedResource()
        defer {
            if startedAccess { game.stopAccessingSecurityScopedResource() }
        }

        guard game.isFileURL,
              (try? game.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: game.path) else {
            throw ModernLaunchError.fileNotReadable(game)
        }

        let compatibilityProfile = engine == .azahar ? azaharCompatibilityProfile : nil
        let selectedApplication: URL?
        if compatibilityProfile != nil {
            guard let bundled = AzaharCompatibility.application() else { throw ModernLaunchError.azaharCompatibilityMissing }
            selectedApplication = bundled
        } else {
            selectedApplication = installedApplication(for: engine, override: application)
        }
        guard let application = selectedApplication, executable(in: application, for: engine) != nil else {
            throw ModernLaunchError.emulatorNotFound(engine)
        }

        if engine == .azahar, azaharVulkanResolution != nil, azaharIsRunning(using: application) {
            throw ModernLaunchError.emulatorAlreadyRunning(engine)
        }
        if launching.contains(engine) || processes[engine]?.isRunning == true
            || runningApplication(engine, source: application) != nil {
            throw ModernLaunchError.emulatorAlreadyRunning(engine)
        }
        launching.insert(engine)
        defer { launching.remove(engine) }

        var temporaryDirectory: URL?
        var handedOff = false
        defer {
            if !handedOff, let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
        }
        let profile: URL?
        if engine == .ryubing {
            if let switchRenderScale, ModernPlatform.detect(game) == .nintendoSwitch,
               !SwitchStandaloneProgram.usesGameWindow(game),
               let native = SwitchSystemProfile(engine: .ryubing, application: application, game: game,
                                                ryubingHomebrewProfile: ryubingHomebrewProfile) {
                let staged = try await Task.detached {
                    try RyubingGameGraphics.stage(switchRenderScale, for: game, application: application, profile: native,
                                                   titleID: switchTitleIDHint)
                }.value
                profile = staged
                temporaryDirectory = staged
            } else {
                profile = SwitchSystemProfile.ryubingLaunchProfile(for: game, homebrew: ryubingHomebrewProfile)
                if let profile { try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true) }
            }
        } else {
            profile = nil
        }
        let arguments = try launchArguments(for: game, engine: engine, profile: profile,
                                            switchRenderScale: switchRenderScale)

        if engine == .melonDS || engine == .azahar {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.allowsRunningApplicationSubstitution = false
            let launchBundle = engine == .azahar
                ? try await Task.detached { try AzaharCompatibility.applicationForLaunch(application) }.value
                : application
            let standaloneEnvironment = engine == .azahar && compatibilityProfile == nil
                ? AzaharSDCard.standaloneEnvironment() : [:]
            if let compatibilityProfile {
                configuration.environment = try AzaharCompatibility.environment(profile: compatibilityProfile,
                                                                                   application: launchBundle)
            } else if !standaloneEnvironment.isEmpty {
                configuration.environment = standaloneEnvironment
            }
            if engine == .azahar, let azaharVulkanResolution {
                let settings: URL
                if let compatibilityProfile {
                    settings = compatibilityProfile.resolvingSymlinksInPath()
                        .appending(path: "config/azahar-emu", directoryHint: .isDirectory)
                } else {
                    settings = try AzaharSDCard.standaloneDirectories(application: launchBundle,
                        home: FileManager.default.homeDirectoryForCurrentUser, environment: standaloneEnvironment).config
                }
                try AzaharVulkanResolution.apply(azaharVulkanResolution, for: game, configurationDirectory: settings)
            }
            let workspace = NSWorkspace.shared
            let opened: NSRunningApplication
            if engine == .azahar {
                // Send the selected file as a macOS document so Launch Services can hand it to Azahar.
                opened = try await workspace.open([game], withApplicationAt: launchBundle, configuration: configuration)
            } else {
                configuration.arguments = arguments
                opened = try await workspace.openApplication(at: launchBundle, configuration: configuration)
            }
            if compatibilityProfile != nil,
               opened.bundleURL?.resolvingSymlinksInPath().path != launchBundle.resolvingSymlinksInPath().path {
                throw ModernLaunchError.azaharCompatibilityMissing
            }
            return
        }

        let session: EdenUpdateSession?
        if engine == .eden, edenGameUpdate != nil || edenGameDLC != nil || edenMotion != nil || switchRenderScale != nil {
            session = try await Task.detached {
                try EdenUpdateSession.create(for: edenGameUpdate, dlc: edenGameDLC, game: game,
                                             application: application, motion: edenMotion, renderScale: switchRenderScale)
            }.value
        } else {
            session = nil
        }
        if let session { temporaryDirectory = session.directory }
        try await startSwitchEngine(engine, from: application, arguments: arguments,
                                    edenConfiguration: session?.configuration, temporaryDirectory: temporaryDirectory,
                                    usesMotion: engine == .eden && edenMotion != nil, reportFailure: onSwitchFailure)
        handedOff = true
    }

    @MainActor public static func openSwitchSettings(for engine: ModernEngine, using override: URL? = nil) async throws {
        if let switchProfileWrite { throw switchProfileWrite }
        guard engine.platform == .nintendoSwitch, let application = installedApplication(for: engine, override: override) else {
            throw ModernLaunchError.emulatorNotFound(engine)
        }
        if let open = runningApplication(engine, source: application) {
            open.activate()
            return
        }
        if let process = processes[engine], process.isRunning {
            NSRunningApplication(processIdentifier: process.processIdentifier)?.activate()
            return
        }
        guard !launching.contains(engine) else { throw ModernLaunchError.emulatorAlreadyRunning(engine) }
        launching.insert(engine)
        defer { launching.remove(engine) }
        var arguments: [String] = []
        if engine == .ryubing, let profile = SwitchSystemProfile.ryubingProfileOverride() {
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
            arguments = ["--root-data-dir", profile.path]
        }
        try await startSwitchEngine(engine, from: application, arguments: arguments)
    }

    @MainActor private static func runningApplication(_ engine: ModernEngine, source: URL) -> NSRunningApplication? {
        let path = source.resolvingSymlinksInPath().path
        let bundleID = Bundle(url: source)?.bundleIdentifier
        return NSWorkspace.shared.runningApplications.first { application in
            guard !application.isTerminated else { return false }
            if application.bundleURL?.resolvingSymlinksInPath().path == path { return true }
            switch engine {
            case .ryubing: return application.bundleIdentifier == "org.ryujinx.Ryujinx"
            case .azahar: return bundleID != nil && application.bundleIdentifier == bundleID
            case .eden:
                return bundleID != nil && application.bundleIdentifier == bundleID &&
                    application.executableURL?.lastPathComponent == engine.executableName
            case .melonDS: return false
            }
        }
    }

    @MainActor private static func startSwitchEngine(_ engine: ModernEngine, from application: URL,
                                                    arguments: [String], edenConfiguration: URL? = nil,
                                                    temporaryDirectory: URL? = nil,
                                                    usesMotion: Bool = false,
                                                    reportFailure: (@MainActor (ModernLaunchError) -> Void)? = nil) async throws {
        let launchBundle = engine == .eden
            ? try await Task.detached { try SwitchSystemProfile.edenApplicationForLaunch(application) }.value
            : application
        guard let binary = executable(in: launchBundle, for: engine) else {
            throw ModernLaunchError.emulatorNotFound(engine)
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = protectedArguments(arguments, for: engine, application: application)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if let edenConfiguration {
            var environment = ProcessInfo.processInfo.environment
            environment["XDG_CONFIG_HOME"] = edenConfiguration.path
            process.environment = environment
        }
        let observer = SwitchExitObserver()
        process.terminationHandler = { child in
            if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
            let failure = switchFailure(engine, status: child.terminationStatus, reason: child.terminationReason)
            Task { @MainActor in
                if processes[engine] === child { processes.removeValue(forKey: engine) }
                if edenMotionProcess === child { edenMotionProcess = nil }
                if let failure { observer.report?(failure) }
            }
        }
        try process.run()
        processes[engine] = process
        if usesMotion { edenMotionProcess = process }

        // The launch call handles early exits. After it returns, report failures from this child.
        try? await Task.sleep(for: .milliseconds(500))
        guard process.isRunning else {
            throw ModernLaunchError.emulatorExited(engine, process.terminationStatus)
        }
        observer.report = reportFailure
    }

    static func switchFailure(_ engine: ModernEngine, status: Int32,
                              reason: Process.TerminationReason) -> ModernLaunchError? {
        let signaled = reason == .uncaughtSignal
        if signaled {
            guard ![SIGTERM, SIGINT, SIGKILL].contains(status) else { return nil }
        } else {
            guard status != 0 else { return nil }
        }
        return .switchEngineFailed(engine, status: status, signaled: signaled)
    }

    static func protectedArguments(_ arguments: [String], for engine: ModernEngine, application: URL,
                                   studioBundle: URL = Bundle.main.bundleURL) -> [String] {
        // The GUI updater would invalidate the embedded signature. The standalone parser
        // does not accept GUI flags and does not include the updater.
        guard engine == .ryubing, !arguments.contains("--no-gui"),
              BundledEngineCache.containsEmbedded(application, in: studioBundle) else {
            return arguments
        }
        return ["--hide-updates"] + arguments
    }

    static func executable(in application: URL, for engine: ModernEngine) -> URL? {
        guard application.isFileURL,
              application.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }

        // The shipped executables all have a canonical path, even when Info.plist omits it.
        let launcher = application.appending(path: "Contents/MacOS/\(engine.executableName)")
        if FileManager.default.isExecutableFile(atPath: launcher.path),
           (try? launcher.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            return launcher
        }
        guard (try? application.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let registered = Bundle(url: application)?.executableURL,
              registered.lastPathComponent.caseInsensitiveCompare(engine.executableName) == .orderedSame,
              FileManager.default.isExecutableFile(atPath: registered.path),
              (try? registered.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return registered
    }
}

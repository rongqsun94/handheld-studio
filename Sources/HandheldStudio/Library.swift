import AppKit
import Foundation
import ModernPlatforms
import ROMCatalog

enum Platform: String, CaseIterable, Codable, Identifiable {
    case gb, gbc, gba, ds, threeDS, switchConsole

    var id: String { rawValue }

    var name: String {
        switch self {
        case .gb: return "Game Boy"
        case .gbc: return "Game Boy Color"
        case .gba: return "Game Boy Advance"
        case .ds: return "Nintendo DS"
        case .threeDS: return "Nintendo 3DS"
        case .switchConsole: return "Nintendo Switch"
        }
    }

    var shortName: String {
        switch self {
        case .gb: return "GB"
        case .gbc: return "GBC"
        case .gba: return "GBA"
        case .ds: return "DS"
        case .threeDS: return "3DS"
        case .switchConsole: return "Switch"
        }
    }

    var icon: String {
        switch self {
        case .gb, .gbc: return "rectangle.portrait"
        case .gba: return "rectangle.roundedtop"
        case .ds, .threeDS: return "rectangle.split.1x2"
        case .switchConsole: return "gamecontroller"
        }
    }

    var modern: ModernPlatform? {
        switch self {
        case .threeDS: return .nintendo3DS
        case .switchConsole: return .nintendoSwitch
        default: return nil
        }
    }

    var core: String? {
        romPlatform.coreName
    }

    var supportsCartridgePatches: Bool {
        switch self {
        case .gb, .gbc, .gba, .ds: true
        case .threeDS, .switchConsole: false
        }
    }

    var cable: LinkCable? {
        switch self {
        case .gb, .gbc: .gameBoy
        case .gba: .gameBoyAdvance
        default: nil
        }
    }

    var romPlatform: ROMPlatform {
        switch self {
        case .gb: .gb
        case .gbc: .gbc
        case .gba: .gba
        case .ds: .nds
        case .threeDS: .threeDS
        case .switchConsole: .switchConsole
        }
    }

    static func detect(_ url: URL) -> Self? {
        switch url.pathExtension.lowercased() {
        case "gb":
            guard let file = try? FileHandle(forReadingFrom: url) else { return .gb }
            defer { try? file.close() }
            try? file.seek(toOffset: 0x143)
            let flag = (try? file.read(upToCount: 1))?.first
            return flag == 0x80 || flag == 0xC0 ? .gbc : .gb
        case "gbc": return .gbc
        case "gba": return .gba
        case "nds": return .ds
        default:
            switch ModernPlatform.detect(url) {
            case .nintendoDS: return .ds
            case .nintendo3DS: return .threeDS
            case .nintendoSwitch: return .switchConsole
            case nil: return nil
            }
        }
    }
}

enum LinkCable {
    case gameBoy, gameBoyAdvance

    var title: String {
        switch self {
        case .gameBoy: "GB／GBC 联机线"
        case .gameBoyAdvance: "GBA 联机线"
        }
    }

    var coreName: String {
        switch self {
        case .gameBoy: "sameboy_libretro.dylib"
        case .gameBoyAdvance: "mgba_splitscreen_libretro.dylib"
        }
    }

    var saveFolder: String {
        switch self {
        case .gameBoy: "GB Link"
        case .gameBoyAdvance: "GBA Link"
        }
    }
}

struct Slot2Cartridge: Codable, Hashable {
    let id: UUID
    let rom: URL
    let hasSave: Bool
    var pair: Slot2PairSeed? = nil

    static let saveCore = "melondsds_slot2_libretro.dylib"
}

enum ThreeDSLaunchMode: String, CaseIterable, Identifiable {
    case automatic, standalone, compatibility

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "自动（内置优先）"
        case .standalone: "独立 Azahar"
        case .compatibility: "Azahar \(AzaharCompatibility.version)"
        }
    }
}

enum DSResolution: Int, CaseIterable, Identifiable {
    case native = 1, double, triple, quadruple

    static let coreName = "melondsds_opengl_libretro.dylib"
    var id: Self { self }
    var title: String { self == .native ? "原始" : "\(rawValue)×" }
}

enum DSClockMode: String, CaseIterable, Identifiable {
    case mac, emulated

    var id: Self { self }

    var title: String {
        switch self {
        case .mac: "跟随 Mac 本地时间"
        case .emulated: "随模拟运行"
        }
    }
}

enum DSFirmwareLanguage: String, CaseIterable, Identifiable {
    case firmware, japanese = "ja", english = "en", french = "fr", german = "de", italian = "it", spanish = "es"

    var id: Self { self }
    var coreOption: String? { self == .firmware ? nil : rawValue }
    var profileSuffix: String { coreOption.map { "-Language-\($0)" } ?? "" }

    var title: String {
        switch self {
        case .firmware: "跟随固件"
        case .japanese: "日语"
        case .english: "英语"
        case .french: "法语"
        case .german: "德语"
        case .italian: "意大利语"
        case .spanish: "西班牙语"
        }
    }
}

struct ThreeDSBackupIdentity: Codable, Hashable {
    let decodedDigest: String
    var compressedDigests: Set<String>

    func alternateDigests(current: String, isCompressed: Bool) -> Set<String> {
        if isCompressed {
            return compressedDigests.contains(current) ? [decodedDigest] : []
        }
        return current == decodedDigest ? compressedDigests : []
    }
}

struct Game: Codable, Identifiable, Hashable {
    let id: UUID
    fileprivate(set) var url: URL
    let platform: Platform
    var lastPlayed: Date?
    var bundledSample: Bool?
    var slot2: Slot2Cartridge?
    var catalogName: String?
    var patchedTitle: String?
    var patchReceipt: CartridgePatchReceipt?
    var preferredSwitchEngine: String?
    var preferredSwitchRenderScales: [String: Int]?
    var preferredEdenGraphicsFix: Bool?
    var preferredEdenMotionControllerType: Int?
    var preferredEdenSupportPlay: Bool?
    var preferredThreeDSLaunchMode: String?
    var preferredThreeDSResolution: Int?
    var preferredThreeDSTexturePackEnabled: Bool?
    var threeDSBackupIdentity: ThreeDSBackupIdentity?
    var threeDSInstalledApplication: ThreeDSInstalledApplication?
    var preferredDSInterpreter: Bool?
    var preferredDSResolution: Int?
    var preferredDSClock: String?
    var preferredDSFirmwareLanguage: String?
    var dsSaveProfile: UUID?
    var dsDownloadPlayAdoptions: [DSDownloadPlayAdoption]?
    var dsLinkSaveAdoptions: [DSLinkSaveAdoption]?
    var slot2SaveAdoptions: [Slot2SaveAdoption]?
    var classicSaveProfile: UUID?
    var cableSaveAdoptions: [CableSaveAdoption]?
    var preferredGameBoyModel: GameBoyModel?
    var switchModTitleIDs: [String: String]?
    var switchSaveTitleID: String?
    var switchUpdateTitleID: String?
    var switchEdenUpdates: EdenUpdateChoices?
    var switchDLCTitleID: String?
    var switchEdenDLC: EdenDLCChoices?

    var switchEngine: ModernEngine {
        preferredSwitchEngine == ModernEngine.ryubing.rawValue ? .ryubing : .eden
    }

    func switchRenderScale(for engine: ModernEngine) -> SwitchRenderScale? {
        preferredSwitchRenderScales?[engine.rawValue].flatMap(SwitchRenderScale.init(rawValue:))
    }

    var preferredEdenMotionController: EdenMotionSettings.Controller? {
        preferredEdenMotionControllerType.flatMap(EdenMotionSettings.Controller.init(rawValue:))
    }

    var edenMotionMode: SwitchMotionMode? {
        if preferredEdenSupportPlay == true { return .supportPlay }
        return preferredEdenMotionController.map(SwitchMotionMode.controller)
    }

    var edenWirelessSelection: EdenWirelessContent.Selection? {
        let update = switchEdenUpdates?.startup
        let dlc = switchEdenDLC?.startup
        guard update != nil || dlc != nil else { return nil }
        return EdenWirelessContent.Selection(update: update, dlc: dlc)
    }

    var canFollowRyubingWirelessContent: Bool {
        platform == .switchConsole && SwitchContainerInspection.Format(rawValue: url.pathExtension.lowercased()) != nil
    }

    var threeDSLaunchMode: ThreeDSLaunchMode {
        preferredThreeDSLaunchMode.flatMap(ThreeDSLaunchMode.init(rawValue:)) ?? .automatic
    }

    var threeDSResolution: AzaharVulkanResolution {
        if preferredThreeDSResolution == nil {
            // Cam-2002's Minesweeper repeatedly misses its frame budget on the software core.
            return platform == .threeDS && threeDSBaseTitleID == 0x000400000032E500 ? .double : .native
        }
        guard let resolution = preferredThreeDSResolution.flatMap(AzaharVulkanResolution.init(rawValue:)),
              resolution.rawValue <= 3 else { return .native }
        return resolution
    }

    var threeDSTexturePackEnabled: Bool { preferredThreeDSTexturePackEnabled != false }

    var threeDSBaseTitleID: UInt64? {
        if let installed = threeDSInstalledApplication {
            return installed.titleID >> 32 == 0x00040000 ? installed.titleID : nil
        }
        if ThreeDSFile.requiresInstallation(url) {
            guard let package = ThreeDSGameInspection.inspect(url), package.status == .installableApplication,
                  package.isEncrypted == false, let hex = package.titleID,
                  let id = UInt64(hex, radix: 16), id >> 32 == 0x00040000 else { return nil }
            return id
        }
        return ThreeDSUpdateArchive.baseTitleID(for: url)
    }

    var dsResolution: DSResolution {
        preferredDSResolution.flatMap(DSResolution.init(rawValue:)) ?? .native
    }

    var dsClock: DSClockMode { preferredDSClock.flatMap(DSClockMode.init(rawValue:)) ?? .mac }

    var dsFirmwareLanguage: DSFirmwareLanguage { preferredDSFirmwareLanguage.flatMap(DSFirmwareLanguage.init(rawValue:)) ?? .firmware }

    var gameBoyModel: GameBoyModel { preferredGameBoyModel ?? .automatic }

    var title: String {
        patchedTitle ?? catalogName ?? fileTitle
    }

    var fileTitle: String {
        url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
    }
}

struct StudioError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

struct StudioPaths {
    let data: URL
    let system: URL
    let library: URL

    init(data: URL? = nil) {
        let folders = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        self.data = data ?? folders[0].appendingPathComponent("Handheld Studio", isDirectory: true)
        system = self.data.appendingPathComponent("System", isDirectory: true)
        library = self.data.appendingPathComponent("Library.json")
    }

    var gameSavesDirectory: URL { data.appending(path: "Saves", directoryHint: .isDirectory) }
    var importedGamesDirectory: URL { data.appending(path: "Imported Games", directoryHint: .isDirectory) }
    var patchedGamesDirectory: URL { data.appending(path: "Patched Games", directoryHint: .isDirectory) }

    func gameDirectory(_ game: Game) -> URL {
        gameSavesDirectory.appending(path: game.id.uuidString, directoryHint: .isDirectory)
    }

    func classicBatteryDirectory(_ game: Game) -> URL {
        let root = gameDirectory(game)
        guard let profile = game.classicSaveProfile else { return root }
        return root.appending(path: "Cable Save Profiles/\(profile.uuidString)", directoryHint: .isDirectory)
    }

    func classicBatteryURL(_ game: Game) -> URL {
        classicBatteryDirectory(game).appending(path: "Game.sav")
    }

    func classicClockURL(_ game: Game, printer: Bool = false, legacy: Bool = false) -> URL {
        let directory = legacy ? gameDirectory(game) : classicBatteryDirectory(game)
        return directory.appending(path: printer ? "Printer Clock.rtc" : "Clock.rtc")
    }

    func dsBatteryDirectory(_ game: Game) -> URL {
        let original = gameDirectory(game)
        guard let profile = game.dsSaveProfile else { return original }
        return original.appending(path: "DS Save Profiles/\(profile.uuidString)", directoryHint: .isDirectory)
    }

    func dsBatteryURL(_ game: Game) -> URL {
        dsBatteryDirectory(game).appending(path: "Game.sav")
    }

    var azaharCompatibilityProfile: URL {
        system.appending(path: "Azahar \(AzaharCompatibility.version)", directoryHint: .isDirectory)
    }

    var dsSystemProfile: DSSystemProfile { DSSystemProfile(system: system) }

    var ryubingHomebrewProfile: URL { system.appending(path: "Ryubing Homebrew", directoryHint: .isDirectory) }

    func azaharBuiltInSDCard(for game: Game) -> URL {
        gameDirectory(game).appending(path: "Azahar/sdmc", directoryHint: .isDirectory)
    }

    func linkDirectory(_ cable: LinkCable, _ first: Game, with second: Game) -> URL {
        gameDirectory(first).appendingPathComponent(cable.saveFolder, isDirectory: true)
            .appendingPathComponent(second.id.uuidString, isDirectory: true)
    }

    func wirelessLinkDirectory(_ first: Game, with second: Game, console: LocalWirelessSession.Console) -> URL {
        gameDirectory(first).appendingPathComponent("\(console.name) Link", isDirectory: true)
            .appendingPathComponent(second.id.uuidString, isDirectory: true)
    }

    func slot2Directory(_ game: Game, cartridge: Slot2Cartridge) -> URL {
        gameDirectory(game).appendingPathComponent("Slot-2", isDirectory: true)
            .appendingPathComponent(cartridge.id.uuidString, isDirectory: true)
    }

    func slot2Save(_ game: Game, cartridge: Slot2Cartridge) -> URL {
        slot2Directory(game, cartridge: cartridge).appendingPathComponent("Cartridge.sav")
    }

    func slot2Clock(_ game: Game, cartridge: Slot2Cartridge) -> URL {
        slot2Directory(game, cartridge: cartridge).appendingPathComponent("Cartridge.rtc")
    }

    func slot2DSSave(_ game: Game, cartridge: Slot2Cartridge) -> URL {
        slot2Directory(game, cartridge: cartridge).appending(path: "DS.sav")
    }

    func core(_ name: String) throws -> URL {
        let relative = "Cores/\(ROMPlatform.coreArchitecture)/\(name)"
        var candidates = [URL]()
        let environment = ProcessInfo.processInfo.environment
        if let custom = environment["HANDHELD_CORES"] {
            candidates.append(URL(fileURLWithPath: custom, isDirectory: true).appendingPathComponent(name))
        }
        if let bundleResources = Bundle.main.resourceURL {
            candidates.append(bundleResources.appendingPathComponent(relative))
        }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(relative))
        candidates.append(data.appendingPathComponent(relative))
        guard let result = candidates.first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else {
            throw StudioError("缺少模拟内核 \(name)。请运行 Scripts/fetch-cores.sh 后重新打包。")
        }
        return result
    }

    func threeDSVulkanRenderer() -> (core: URL, driver: URL)? {
        guard let core = try? core("azahar_vulkan_libretro.dylib") else { return nil }
        let packagedDriver = Bundle.main.privateFrameworksURL?.appending(path: "libMoltenVK.dylib")
        let developmentDriver = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "dist/Engines/Azahar.app/Contents/Frameworks/libMoltenVK.dylib")
        guard let driver = [packagedDriver, developmentDriver].compactMap({ $0 })
            .first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else { return nil }
        return (core, driver)
    }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var games: [Game]
    @Published var selected: Game.ID?
    @Published var platform: Platform?
    @Published var search = ""
    let paths: StudioPaths
    private let catalog: PokemonCatalog?
    private let bundledSamples: URL?

    init(paths: StudioPaths, bundledSamples: URL? = Library.bundledSampleDirectory) {
        self.paths = paths
        self.bundledSamples = bundledSamples
        catalog = PokemonCatalog.defaultURL().flatMap { try? PokemonCatalog.load(at: $0) }
        games = (try? Self.readGames(in: paths.library, bundledSamples: bundledSamples)) ?? []
        selected = games.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.first?.id
    }

    nonisolated static var bundledSampleDirectory: URL? {
        Bundle.main.resourceURL?.appending(path: "Test Games", directoryHint: .isDirectory)
    }

    var filtered: [Game] {
        games.filter { game in
            (platform == nil || game.platform == platform) &&
                (search.isEmpty || game.title.localizedStandardContains(search)
                    || game.fileTitle.localizedStandardContains(search))
        }.sorted { lhs, rhs in
            let left = lhs.lastPlayed ?? .distantPast
            let right = rhs.lastPlayed ?? .distantPast
            return left == right ? lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending : left > right
        }
    }

    var selection: Game? { games.first { $0.id == selected } }

    func choose(_ platform: Platform?) {
        self.platform = platform
        if !filtered.contains(where: { $0.id == selected }) {
            selected = filtered.first?.id
        }
    }

    @discardableResult
    func insert(_ urls: [URL]) throws -> Game? {
        try insertGames(urls).last
    }

    func insertBundledSamples(_ urls: [URL]) throws {
        _ = try insertGames(urls, bundled: true)
    }

    @discardableResult
    func importFiles(_ urls: [URL]) async throws -> [Game] {
        let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        let directory = paths.importedGamesDirectory
        let preparation = Task.detached(priority: .userInitiated) {
            try ROMArchiveImport.prepare(urls, in: directory)
        }
        let prepared = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: {
            preparation.cancel()
        }
        try Task.checkCancellation()
        return try insertGames(prepared)
    }

    func prepareThreeDSApplication(_ game: Game) async throws -> Game {
        guard game.platform == .threeDS, ThreeDSFile.requiresInstallation(game.url) else { return game }
        let gameDirectory = paths.gameDirectory(game)
        let sdCard = paths.azaharBuiltInSDCard(for: game)
        let task = Task.detached(priority: .userInitiated) {
            try ThreeDSInstalledApplication.prepare(game, gameDirectory: gameDirectory, sdCard: sdCard)
        }
        let installed = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        if let latest = games.first(where: { $0.id == game.id && $0.url == game.url }),
           latest.threeDSInstalledApplication == installed { return latest }
        var prepared = game
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id && $0.url == game.url }),
                  updated[index].threeDSInstalledApplication.map({ $0 == installed }) != false else {
                throw StudioError("游戏条目已变更，请从游戏库重新打开。")
            }
            updated[index].threeDSInstalledApplication = installed
            prepared = updated[index]
        }
        return prepared
    }

    func prepareThreeDSWirelessProgram(_ game: Game) async throws -> (game: Game, program: URL) {
        guard ThreeDSFile.requiresInstallation(game.url) else { return (game, game.url) }
        let prepared = try await prepareThreeDSApplication(game)
        guard let installed = prepared.threeDSInstalledApplication else {
            throw StudioError("找不到已安装的 3DS 游戏程序。")
        }
        let card = paths.azaharBuiltInSDCard(for: prepared)
        let verification = Task.detached(priority: .userInitiated) {
            let file = try installed.program(in: card)
            let hash = try ThreeDSFile.contentDigest(at: file)
            guard hash.map({ String(format: "%02x", $0) }).joined() == installed.programHash else {
                throw StudioError("已安装的 3DS 程序校验失败。原有游戏进度已保留。")
            }
            return file
        }
        let program = try await withTaskCancellationHandler { try await verification.value } onCancel: { verification.cancel() }
        try Task.checkCancellation()
        return (prepared, program)
    }

    @discardableResult
    func applyCartridgePatch(_ patch: URL, to game: Game, verifying expected: CartridgePatchChecksum? = nil) async throws -> Game {
        guard game.platform.supportsCartridgePatches, games.contains(where: { $0.id == game.id }) else {
            throw StudioError("请先在游戏库中选择支持补丁的卡带游戏。")
        }
        let accessed = [game.url, patch].filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        let folder = paths.patchedGamesDirectory
        let operation = Task.detached(priority: .userInitiated) {
            try CartridgePatchImport.prepare(source: game, patch: patch, in: folder, verifying: expected)
        }
        let prepared = try await withTaskCancellationHandler {
            try await operation.value
        } onCancel: {
            operation.cancel()
        }
        try Task.checkCancellation()
        let output = prepared.url.standardizedFileURL.resolvingSymlinksInPath()
        guard let platform = Platform.detect(output) else {
            throw StudioError("无法识别补丁后的游戏文件。")
        }
        let label = String(patch.deletingPathExtension().lastPathComponent
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        var patched = Game(id: UUID(), url: output, platform: platform, lastPlayed: nil)
        try editLibrary { updated in
            guard let source = updated.first(where: { $0.id == game.id && $0.url == game.url }) else {
                throw StudioError("原游戏已从游戏库移除，请重新导入后应用补丁。")
            }
            if let index = updated.firstIndex(where: { $0.url.standardizedFileURL.resolvingSymlinksInPath() == output }) {
                if prepared.receipt.addsVerification(to: updated[index].patchReceipt) {
                    updated[index].patchReceipt = prepared.receipt
                }
                patched = updated[index]
            } else {
                patched.catalogName = source.catalogName
                patched.patchedTitle = "\(source.title)（\(label.isEmpty ? "补丁版" : label)）"
                patched.patchReceipt = prepared.receipt
                patched.preferredDSInterpreter = source.preferredDSInterpreter
                patched.preferredDSResolution = source.preferredDSResolution
                patched.preferredDSClock = source.preferredDSClock
                patched.preferredDSFirmwareLanguage = source.preferredDSFirmwareLanguage
                if let model = source.preferredGameBoyModel, GameBoyModel.available(for: patched).contains(model) {
                    patched.preferredGameBoyModel = model
                }
                updated.append(patched)
            }
        }
        search = ""
        if self.platform != nil { self.platform = patched.platform }
        selected = patched.id
        return patched
    }

    private func insertGames(_ urls: [URL], bundled: Bool = false) throws -> [Game] {
        let candidates: [Game] = urls.compactMap { input in
            let url = input.standardizedFileURL.resolvingSymlinksInPath()
            guard url.isFileURL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let platform = Platform.detect(url) else { return nil }
            let catalogName = (catalog != nil ? ROMInspection.inspect(url) : nil).flatMap {
                catalog?.match($0)?.title.name
            }
            return Game(id: UUID(), url: url, platform: platform, lastPlayed: nil,
                        bundledSample: bundled ? true : nil, catalogName: catalogName)
        }
        guard !candidates.isEmpty else { throw StudioError("请选择支持的游戏文件。") }
        var added: [Game] = []
        try editLibrary { updated in
            for game in candidates {
                if let index = updated.firstIndex(where: {
                    $0.url.standardizedFileURL.resolvingSymlinksInPath() == game.url
                }) {
                    updated[index].catalogName = game.catalogName
                    if bundled { updated[index].bundledSample = true }
                    added.append(updated[index])
                } else {
                    updated.append(game)
                    added.append(game)
                }
            }
        }
        search = ""
        if platform != nil { platform = added.last?.platform }
        selected = added.last?.id
        return added
    }

    func markPlayed(_ game: Game) throws {
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
            updated[index].lastPlayed = .now
        }
    }

    func setSwitchEngine(_ engine: ModernEngine, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, engine.platform == .nintendoSwitch,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].switchEngine != engine else { return }
        updated[index].preferredSwitchEngine = engine == .eden ? nil : engine.rawValue
        try persist(updated)
    }

    func setSwitchRenderScale(_ scale: SwitchRenderScale?, for game: Game, on engine: ModernEngine) throws {
        var updated = games
        guard game.platform == .switchConsole, engine.platform == .nintendoSwitch,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].switchRenderScale(for: engine) != scale else { return }
        var preferences = updated[index].preferredSwitchRenderScales ?? [:]
        preferences[engine.rawValue] = scale?.rawValue
        updated[index].preferredSwitchRenderScales = preferences.isEmpty ? nil : preferences
        try persist(updated)
    }

    func setEdenMotionMode(_ mode: SwitchMotionMode?, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole,
              let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        let type = mode?.controller?.rawValue
        let supportPlay: Bool? = mode == .supportPlay ? true : nil
        guard updated[index].preferredEdenMotionControllerType != type || updated[index].preferredEdenSupportPlay != supportPlay else { return }
        updated[index].preferredEdenMotionControllerType = type
        updated[index].preferredEdenSupportPlay = supportPlay
        try persist(updated)
    }

    func setEdenGraphicsFix(_ enabled: Bool, for game: Game) throws {
        guard game.platform == .switchConsole else { return }
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
            updated[index].preferredEdenGraphicsFix = enabled ? true : nil
        }
    }

    func setThreeDSLaunchMode(_ mode: ThreeDSLaunchMode, for game: Game) throws {
        var updated = games
        guard game.platform == .threeDS, !ThreeDSFile.requiresInstallation(game.url),
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].threeDSLaunchMode != mode else { return }
        updated[index].preferredThreeDSLaunchMode = mode == .automatic ? nil : mode.rawValue
        try persist(updated)
    }

    func setThreeDSResolution(_ resolution: AzaharVulkanResolution, for game: Game) throws {
        var updated = games
        guard game.platform == .threeDS, resolution.rawValue <= 3,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].preferredThreeDSResolution != resolution.rawValue else { return }
        updated[index].preferredThreeDSResolution = resolution.rawValue
        try persist(updated)
    }

    func setThreeDSTexturePackEnabled(_ enabled: Bool, for game: Game) throws {
        var updated = games
        guard game.platform == .threeDS,
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].threeDSTexturePackEnabled != enabled else { return }
        updated[index].preferredThreeDSTexturePackEnabled = enabled ? nil : false
        try persist(updated)
    }

    func switchThreeDSRepresentation(of game: Game, to input: URL) async throws {
        let replacement = input.standardizedFileURL.resolvingSymlinksInPath()
        let usesCompression = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
        guard game.platform == .threeDS, ThreeDSFile.supportsRepresentationSwitch(game.url),
              ThreeDSFile.supportsRepresentationSwitch(replacement),
              usesCompression != ThreeDSFile.compressedExtensions.contains(replacement.pathExtension.lowercased()) else {
            throw StudioError("请选择同一份游戏的压缩版或原始版。")
        }
        let task = Task.detached(priority: .userInitiated) {
            for candidate in [game.url, replacement] {
                guard let inspection = ThreeDSGameInspection.inspect(candidate), inspection.status == .clearExecutable,
                      (inspection.isCompressed == true) ==
                        ThreeDSFile.compressedExtensions.contains(candidate.pathExtension.lowercased()) else {
                    throw StudioError("请选择文件格式与扩展名一致、可运行的 3DS 游戏。")
                }
            }
            let original = try ThreeDSFile.backupDigests(at: game.url)
            let alternate = try ThreeDSFile.backupDigests(at: replacement)
            guard original.content == alternate.content else {
                throw StudioError("所选备份的游戏内容不同。请选择同一份备份的压缩版或原始版。")
            }
            let compressed = usesCompression ? original.file : alternate.file
            let usesOverrides = [game.url, replacement].contains(where: ThreeDSFile.hasProgramOverrides(at:))
            return (decoded: original.content.description, compressed: compressed.description, usesOverrides: usesOverrides)
        }
        let verified = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        let root = paths.gameDirectory(game)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = try SaveProfileAccess(root)
        defer { withExtendedLifetime(access) {} }
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id && $0.url == game.url }) else {
                throw StudioError("游戏条目已变更，请重新打开游戏菜单。")
            }
            guard !updated.contains(where: { $0.url == replacement && $0.id != game.id }) else {
                throw StudioError("这份备份已有独立游戏条目。请选择另一个文件。")
            }
            updated[index].url = replacement
            if verified.usesOverrides {
                updated[index].threeDSBackupIdentity = nil
            } else {
                var backups = updated[index].threeDSBackupIdentity ?? ThreeDSBackupIdentity(
                    decodedDigest: verified.decoded, compressedDigests: [])
                if backups.decodedDigest != verified.decoded {
                    backups = ThreeDSBackupIdentity(decodedDigest: verified.decoded, compressedDigests: [])
                }
                backups.compressedDigests.insert(verified.compressed)
                updated[index].threeDSBackupIdentity = backups
            }
        }
        selected = game.id
    }

    func setSwitchModTitleID(_ title: String, engine: ModernEngine, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, engine.platform == .nintendoSwitch,
              let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].switchModTitleIDs?[engine.rawValue] != title else { return }
        var titles = updated[index].switchModTitleIDs ?? [:]
        titles[engine.rawValue] = title
        updated[index].switchModTitleIDs = titles
        try persist(updated)
    }

    func setSwitchSaveTitleID(_ title: String, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }), updated[index].switchSaveTitleID != title else { return }
        updated[index].switchSaveTitleID = title
        try persist(updated)
    }

    func setSwitchUpdates(title: String, engine: ModernEngine, choices: SwitchUpdateChoices, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        updated[index].switchUpdateTitleID = title
        if engine == .eden { updated[index].switchEdenUpdates = EdenUpdateChoices(titleID: title, choices: choices) }
        if updated != games { try persist(updated) }
    }

    func setSwitchDLC(title: String, eden: EdenDLCChoices?, for game: Game) throws {
        var updated = games
        guard game.platform == .switchConsole, let title = SwitchTitleID.normalize(title),
              let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        updated[index].switchDLCTitleID = title
        if let eden { updated[index].switchEdenDLC = eden }
        if updated != games { try persist(updated) }
    }

    func setDSInterpreter(_ enabled: Bool, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              (updated[index].preferredDSInterpreter == true) != enabled else { return }
        updated[index].preferredDSInterpreter = enabled ? true : nil
        try persist(updated)
    }

    func setDSResolution(_ resolution: DSResolution, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].dsResolution != resolution else { return }
        updated[index].preferredDSResolution = resolution == .native ? nil : resolution.rawValue
        try persist(updated)
    }

    func setDSClock(_ mode: DSClockMode, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].dsClock != mode else { return }
        updated[index].preferredDSClock = mode == .mac ? nil : mode.rawValue
        try persist(updated)
    }

    func setDSFirmwareLanguage(_ language: DSFirmwareLanguage, for game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              updated[index].dsFirmwareLanguage != language else { return }
        updated[index].preferredDSFirmwareLanguage = language.coreOption
        try persist(updated)
    }

    func withDSiProfile<Value>(for requested: Game, perform operation: (DSiGameProfile) throws -> Value) throws -> Value {
        let lock = try SaveProfileAccess(paths.data)
        defer { withExtendedLifetime(lock) {} }
        let latest = try Self.readGames(in: paths.library, bundledSamples: bundledSamples)
        guard let game = latest.first(where: { $0.id == requested.id }), game.platform == .ds,
              game.url == requested.url, game.dsSaveProfile == requested.dsSaveProfile else {
            throw StudioError("游戏卡带或当前 DS 进度已变更，请重新打开 DSi 模式设置。")
        }
        return try operation(DSiGameProfile(game: game, paths: paths))
    }

    func setGameBoyModel(_ model: GameBoyModel, for game: Game) throws {
        guard game.platform == .gb || game.platform == .gbc else { return }
        try editLibrary { updated in
            guard let index = updated.firstIndex(where: { $0.id == game.id }),
                  updated[index].gameBoyModel != model else { return }
            guard GameBoyModel.available(for: updated[index]).contains(model) else {
                throw StudioError("这张卡带不支持所选的 Game Boy 主机模式。")
            }
            updated[index].preferredGameBoyModel = model == .automatic ? nil : model
        }
    }

    func adoptDSDownloadPlaySaves(host: Game, source: Game) throws {
        guard let currentHost = games.first(where: { $0.id == host.id }),
              let currentSource = games.first(where: { $0.id == source.id }) else {
            throw StudioError("请先把迁移两端的 DS 游戏加入游戏库。")
        }
        let work = DSDownloadPlaySaves(paths: paths, host: currentHost, source: currentSource)
        try work.withAdoptableProfiles { adoption in
            try editLibrary { updated in
                let indices = try downloadPlayIndices(in: updated, host: currentHost, source: currentSource)
                updated[indices.host].dsSaveProfile = adoption.profile
                updated[indices.source].dsSaveProfile = adoption.profile
                var history = updated[indices.host].dsDownloadPlayAdoptions ?? []
                history.append(adoption)
                updated[indices.host].dsDownloadPlayAdoptions = history
            }
        }
    }

    func dsDownloadPlaySelection(host: Game, source: Game) -> DSDownloadPlaySelection? {
        guard let currentHost = games.first(where: { $0.id == host.id }),
              let currentSource = games.first(where: { $0.id == source.id }),
              let adoption = currentHost.dsDownloadPlayAdoptions?.last(where: {
                  $0.selection(host: currentHost, source: currentSource) != nil
              }) else {
            return nil
        }
        return adoption.selection(host: currentHost, source: currentSource)
    }

    func setDSDownloadPlaySelection(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                    adoption requested: DSDownloadPlayAdoption? = nil) throws {
        guard let currentHost = games.first(where: { $0.id == host.id }),
              let currentSource = games.first(where: { $0.id == source.id }),
              let history = currentHost.dsDownloadPlayAdoptions,
              let adoption = requested ?? history.last(where: { $0.selection(host: currentHost, source: currentSource) != nil }),
              history.contains(adoption),
              let current = adoption.selection(host: currentHost, source: currentSource) else {
            throw StudioError("这两款游戏没有可一起恢复的迁移记录。")
        }
        guard current != selection else { return }
        let work = DSDownloadPlaySaves(paths: paths, host: currentHost, source: currentSource)
        try work.withSelectableProfiles(selection, adoption: adoption) {
            try editLibrary { updated in
                let indices = try downloadPlayIndices(in: updated, host: currentHost, source: currentSource)
                guard updated[indices.host].dsDownloadPlayAdoptions?.contains(adoption) == true else {
                    throw StudioError("这组游戏的迁移记录已更新。")
                }
                let profiles = adoption.profiles(for: selection)
                updated[indices.host].dsSaveProfile = profiles.host
                updated[indices.source].dsSaveProfile = profiles.source
            }
        }
    }

    func dsMigrationChain(host: Game, source: Game, adoption: DSDownloadPlayAdoption) -> DSMigrationChain? {
        guard let currentHost = games.first(where: { $0.id == host.id }),
              let currentSource = games.first(where: { $0.id == source.id }),
              let earlier = currentSource.slot2SaveAdoptions?.last(where: { $0.profile == adoption.previousSourceProfile }),
              let gba = games.first(where: { $0.id == earlier.seed.sourceID }) else { return nil }
        return DSMigrationChain(host: currentHost, source: currentSource, gba: gba, download: adoption, slot2: earlier)
    }

    func setDSMigrationChainSelection(_ selection: DSDownloadPlaySelection, host: Game, source: Game,
                                      adoption: DSDownloadPlayAdoption) throws {
        guard let chain = dsMigrationChain(host: host, source: source, adoption: adoption), let current = chain.selection else {
            throw StudioError("三款游戏当前使用的进度与所选迁移记录不同。")
        }
        guard current != selection else { return }
        try chain.withSelection(selection, paths: paths) {
            try editLibrary { updated in
                let indices = try downloadPlayIndices(in: updated, host: chain.host, source: chain.source)
                guard let gbaIndex = updated.firstIndex(where: { $0.id == chain.gba.id && $0.url == chain.gba.url && $0.platform == .gba }),
                      updated[gbaIndex].classicSaveProfile == chain.gba.classicSaveProfile,
                      updated[indices.source].slot2SaveAdoptions?.contains(chain.slot2) == true,
                      updated[indices.host].dsDownloadPlayAdoptions?.contains(chain.download) == true else {
                    throw StudioError("游戏库中的迁移进度已变更，请重新打开迁移记录。")
                }
                let target = chain.profiles(for: selection)
                updated[indices.host].dsSaveProfile = target.host
                updated[indices.source].dsSaveProfile = target.source
                updated[gbaIndex].classicSaveProfile = target.gba
            }
        }
    }

    private func downloadPlayIndices(in items: [Game], host: Game, source: Game) throws -> (host: Int, source: Int) {
        guard let hostIndex = items.firstIndex(where: { $0.id == host.id }),
              let sourceIndex = items.firstIndex(where: { $0.id == source.id }),
              items[hostIndex].url == host.url, items[sourceIndex].url == source.url,
              items[hostIndex].dsSaveProfile == host.dsSaveProfile,
              items[sourceIndex].dsSaveProfile == source.dsSaveProfile else {
            throw StudioError("游戏库中的单人存档已变更。两份迁移存档仍保留。")
        }
        return (hostIndex, sourceIndex)
    }

    func adoptDSLinkSaves(first: Game, second: Game, sides: [CableSaveSide]) throws {
        let pair = try dsLinkPair(first: first, second: second)
        let saves = DSLinkSoloSaves(paths: paths, first: pair.first, second: pair.second)
        try saves.withAdoptableProfiles(sides: sides) { adoption in
            try editLibrary { updated in
                let indices = try dsLinkIndices(in: updated, first: pair.first, second: pair.second)
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].dsSaveProfile = adoption.profile
                }
                var history = updated[indices[0]].dsLinkSaveAdoptions ?? []
                history.append(adoption)
                updated[indices[0]].dsLinkSaveAdoptions = history
            }
        }
    }

    func selectDSLinkSaves(_ selection: CableSaveSelection, first: Game, second: Game, adoption: DSLinkSaveAdoption) throws {
        let pair = try dsLinkPair(first: first, second: second)
        guard pair.first.dsLinkSaveAdoptions?.contains(adoption) == true,
              let current = adoption.selection(first: pair.first, second: pair.second) else {
            throw StudioError("找不到与当前 DS 单人存档对应的联机记录。")
        }
        guard current != selection else { return }
        let saves = DSLinkSoloSaves(paths: paths, first: pair.first, second: pair.second)
        try saves.withSelection(selection, adoption: adoption) {
            try editLibrary { updated in
                let indices = try dsLinkIndices(in: updated, first: pair.first, second: pair.second)
                guard updated[indices[0]].dsLinkSaveAdoptions?.contains(adoption) == true else {
                    throw StudioError("这组 DS 联机存档的历史已在另一个窗口更新。")
                }
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].dsSaveProfile =
                        selection == .adopted ? adoption.profile : participant.previousProfile
                }
            }
        }
    }

    private func dsLinkPair(first: Game, second: Game) throws -> (first: Game, second: Game) {
        guard let player1 = games.first(where: { $0.id == first.id && $0.platform == .ds }),
              let player2 = games.first(where: { $0.id == second.id && $0.platform == .ds }) else {
            throw StudioError("请选择游戏库里的两位 DS 联机玩家。")
        }
        return (player1, player2)
    }

    func validateDSLinkSoloSelection(first: Game, second: Game) throws {
        let latest = try Self.readGames(in: paths.library, bundledSamples: bundledSamples)
        _ = try dsLinkIndices(in: latest, first: first, second: second)
    }

    private func dsLinkIndices(in items: [Game], first: Game, second: Game) throws -> [Int] {
        func managedCartridge(_ game: Game) -> Slot2Cartridge? { game.slot2.flatMap { $0.pair == nil ? nil : $0 } }
        return try [first, second].map { game in
            guard let index = items.firstIndex(where: { $0.id == game.id && $0.platform == .ds }),
                  items[index].url == game.url, items[index].dsSaveProfile == game.dsSaveProfile,
                  managedCartridge(items[index]) == managedCartridge(game) else {
                throw StudioError("游戏库中的 DS 单人存档已变更。联机存档仍然保留。")
            }
            return index
        }
    }

    func adoptCableSaves(first: Game, second: Game, sides: [CableSaveSide], expectedSizes: [CableSaveSide: Int]) throws {
        guard let cable = first.platform.cable, cable == second.platform.cable else {
            throw StudioError("请选择支持同一种联机方式的两款游戏。")
        }
        let work = CableLinkSaves(paths: paths, cable: cable, first: first, second: second)
        try work.withAdoptableProfiles(sides: sides, expectedSizes: expectedSizes) { adoption in
            try editLibrary { updated in
                let indices = try cableSaveIndices(in: updated, first: first, second: second)
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].classicSaveProfile = adoption.profile
                }
                var history = updated[indices[0]].cableSaveAdoptions ?? []
                history.append(adoption)
                updated[indices[0]].cableSaveAdoptions = history
            }
        }
    }

    func selectCableSaves(_ selection: CableSaveSelection, first: Game, second: Game) throws {
        guard let cable = first.platform.cable, cable == second.platform.cable,
              let adoption = first.cableSaveAdoptions?.last(where: { $0.opponentID == second.id }),
              let current = adoption.selection(first: first, second: second) else {
            throw StudioError("这组游戏的存档选择已变更。")
        }
        guard current != selection else { return }
        let work = CableLinkSaves(paths: paths, cable: cable, first: first, second: second)
        try work.withSelectableProfiles(selection, adoption: adoption) {
            try editLibrary { updated in
                let indices = try cableSaveIndices(in: updated, first: first, second: second)
                guard updated[indices[0]].cableSaveAdoptions?.last(where: { $0.opponentID == second.id }) == adoption else {
                    throw StudioError("这组游戏的存档记录已在另一个窗口更新。")
                }
                for participant in adoption.participants {
                    updated[indices[participant.side.rawValue - 1]].classicSaveProfile =
                        selection == .adopted ? adoption.profile : participant.previousProfile
                }
            }
        }
    }

    private func cableSaveIndices(in items: [Game], first: Game, second: Game) throws -> [Int] {
        try [first, second].map { game in
            guard let index = items.firstIndex(where: { $0.id == game.id }),
                  items[index].url == game.url, items[index].platform == game.platform,
                  items[index].classicSaveProfile == game.classicSaveProfile else {
                throw StudioError("游戏库中的单人进度已变更，请重新打开联机设置。")
            }
            return index
        }
    }

    func attachSlot2(rom: URL, save: URL?, to game: Game) throws {
        var updated = games
        guard game.platform == .ds, let index = updated.firstIndex(where: { $0.id == game.id }),
              rom.pathExtension.lowercased() == "gba",
              (try? rom.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw StudioError("请为 Nintendo DS 游戏选择一个 .gba 卡带文件。")
        }
        let cartridge = Slot2Cartridge(id: UUID(), rom: rom.standardizedFileURL, hasSave: save != nil)
        let folder = paths.slot2Directory(game, cartridge: cartridge)
        let access: SaveProfileAccess?
        if let save {
            guard (try? paths.core(Slot2Cartridge.saveCore)) != nil else {
                throw StudioError("这个构建缺少支持 GBA 存档写回的 melonDS 内核。")
            }
            let size = try save.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard size.isRegularFile == true, let byteCount = size.fileSize,
                  (1...1_048_576).contains(byteCount) else {
                throw StudioError("请选择有效的 GBA 存档文件。")
            }
            let bytes = try Data(contentsOf: save)
            guard bytes.count == byteCount else { throw StudioError("GBA 存档大小已变更，请重新选择。") }
            let root = paths.gameDirectory(game)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            access = try SaveProfileAccess(root)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Slot2PairedSaves.writeCartridgeSave(bytes, paths: paths, host: game, cartridge: cartridge)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        } else {
            access = nil
        }
        defer { withExtendedLifetime(access) {} }
        updated[index].slot2 = cartridge
        do { try persist(updated) }
        catch {
            if save != nil { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
    }

    func attachManagedSlot2(source: Game, to host: Game) throws {
        guard (try? paths.core(Slot2Cartridge.saveCore)) != nil else {
            throw StudioError("这个构建缺少支持 GBA 存档写回的 melonDS 内核。")
        }
        let work = Slot2PairedSaves(paths: paths, host: host, source: source)
        try work.withPreparedCartridge { cartridge in
            try editLibrary { updated in
                let indices = try slot2Indices(in: updated, host: host, source: source)
                updated[indices.host].slot2 = cartridge
            }
        }
    }

    func adoptSlot2Saves(host: Game, source: Game) throws {
        guard let cartridge = host.slot2, cartridge.pair?.sourceID == source.id else {
            throw StudioError("请先从游戏库插入带存档的 GBA 卡带。")
        }
        let work = Slot2PairedSaves(paths: paths, host: host, source: source)
        try work.withAdoption(cartridge: cartridge) { adoption in
            try editLibrary { updated in
                let indices = try slot2Indices(in: updated, host: host, source: source)
                updated[indices.host].dsSaveProfile = adoption.profile
                updated[indices.source].classicSaveProfile = adoption.profile
                updated[indices.host].slot2SaveAdoptions = (updated[indices.host].slot2SaveAdoptions ?? []) + [adoption]
                updated[indices.host].slot2 = nil
            }
        }
    }

    func selectSlot2Saves(_ selection: Slot2SaveSelection, adoption: Slot2SaveAdoption, host: Game, source: Game) throws {
        guard let current = adoption.selection(host: host, source: source),
              host.slot2SaveAdoptions?.contains(adoption) == true else {
            throw StudioError("这组游戏的单人进度已变更。")
        }
        guard selection != current else { return }
        let work = Slot2PairedSaves(paths: paths, host: host, source: source)
        try work.withSelection(selection, adoption: adoption) {
            try editLibrary { updated in
                let indices = try slot2Indices(in: updated, host: host, source: source)
                guard updated[indices.host].slot2SaveAdoptions?.contains(adoption) == true else {
                    throw StudioError("找不到所选的双卡存档记录。")
                }
                updated[indices.host].dsSaveProfile = selection == .migrated ? adoption.profile : adoption.seed.dsProfile
                updated[indices.source].classicSaveProfile = selection == .migrated ? adoption.profile : adoption.seed.gbaProfile
            }
        }
    }

    private func slot2Indices(in items: [Game], host: Game, source: Game) throws -> (host: Int, source: Int) {
        guard host.platform == .ds, source.platform == .gba,
              let hostIndex = items.firstIndex(where: { $0.id == host.id && $0.url == host.url && $0.platform == .ds }),
              let sourceIndex = items.firstIndex(where: { $0.id == source.id && $0.url == source.url && $0.platform == .gba }),
              items[hostIndex].slot2 == host.slot2, items[hostIndex].dsSaveProfile == host.dsSaveProfile,
              items[sourceIndex].classicSaveProfile == source.classicSaveProfile else {
            throw StudioError("游戏库中的卡带或单人进度已变更，请重新打开双卡设置。")
        }
        return (hostIndex, sourceIndex)
    }

    func ejectSlot2(from game: Game) throws {
        var updated = games
        guard let index = updated.firstIndex(where: { $0.id == game.id }) else { return }
        updated[index].slot2 = nil
        try persist(updated)
    }

    func remove(_ game: Game) throws {
        try persist(games.filter { $0.id != game.id })
        if selected == game.id { selected = filtered.first?.id }
    }

    private func persist(_ updated: [Game]) throws {
        try editLibrary { latest in
            guard latest == games else {
                games = latest
                if !games.contains(where: { $0.id == selected }) { selected = filtered.first?.id }
                throw StudioError("游戏库已在另一个窗口更新。已载入最新内容，请重试。")
            }
            latest = updated
        }
    }

    private func editLibrary(_ change: (inout [Game]) throws -> Void) throws {
        try FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
        let lock = try SaveProfileAccess(paths.data)
        defer { withExtendedLifetime(lock) {} }
        var updated: [Game]
        do {
            updated = try Self.readGames(in: paths.library, bundledSamples: bundledSamples)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            updated = []
        }
        try change(&updated)
        try JSONEncoder().encode(updated).write(to: paths.library, options: .atomic)
        games = updated
    }

    private static func readGames(in archive: URL, bundledSamples: URL?) throws -> [Game] {
        let stored = try JSONDecoder().decode([Game].self, from: Data(contentsOf: archive))
        guard let bundledSamples else { return stored }
        return stored.map { game in
            let previous = game.url.deletingLastPathComponent()
            let resources = previous.deletingLastPathComponent()
            let contents = resources.deletingLastPathComponent()
            let application = contents.deletingLastPathComponent()
            guard game.url.isFileURL, previous.lastPathComponent == "Test Games", resources.lastPathComponent == "Resources",
                  contents.lastPathComponent == "Contents",
                  game.bundledSample == true || application.lastPathComponent == "Handheld Studio.app",
                  !FileManager.default.fileExists(atPath: game.url.path) else { return game }
            let candidate = bundledSamples.appending(path: game.url.lastPathComponent).resolvingSymlinksInPath()
            guard (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  Platform.detect(candidate) == game.platform else { return game }
            var relocated = game
            relocated.url = candidate
            relocated.bundledSample = true
            return relocated
        }
    }
}

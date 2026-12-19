import Foundation
import ModernPlatforms
import ROMCatalog

struct Slot2Cartridge: Codable, Hashable {
    let id: UUID
    let rom: URL
    let hasSave: Bool
    var pair: Slot2PairSeed? = nil

    static let legacySaveCore = "melondsds_slot2_libretro.dylib"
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

    mutating func relocate(to url: URL) {
        self.url = url
    }

    func relocatedBundledSample(to url: URL) -> Self {
        var game = self
        game.relocate(to: url)
        game.bundledSample = true
        return game
    }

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

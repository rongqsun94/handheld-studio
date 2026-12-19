import Foundation
import ModernPlatforms
import ROMCatalog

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
        try core(preferred: name, alternatives: [])
    }

    func enhancedCore(for platform: ROMPlatform) -> URL? {
        let names = platform.enhancedCoreNames
        guard let preferred = names.first else { return nil }
        return try? core(preferred: preferred, alternatives: Array(names.dropFirst()))
    }

    private func core(preferred name: String, alternatives: [String]) throws -> URL {
        let names = [name] + alternatives
        for directory in coreDirectories {
            for name in names {
                let candidate = directory.appendingPathComponent(name)
                if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate }
            }
        }
        throw MacLaunchError.missingCore(name: name)
    }

    private var coreDirectories: [URL] {
        let relative = "Cores/\(ROMPlatform.coreArchitecture)"
        var directories = [URL]()
        let environment = ProcessInfo.processInfo.environment
        if let custom = environment["HANDHELD_CORES"] {
            directories.append(URL(fileURLWithPath: custom, isDirectory: true))
        }
        if let bundleResources = Bundle.main.resourceURL {
            directories.append(bundleResources.appendingPathComponent(relative))
        }
        directories.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(relative))
        directories.append(data.appendingPathComponent(relative))
        return directories
    }

    func dsAccessoryCoreCandidates() -> [URL] {
        let directories = coreDirectories
        return [ROMPlatform.dsUnifiedCore, DSAccessoryCores.legacyName].flatMap { name in
            directories.map { $0.appendingPathComponent(name) }
                .filter { FileManager.default.isReadableFile(atPath: $0.path) }
        }
    }

    func dsCore(resolution: DSResolution, writableSlot2: Bool = false) throws -> URL {
        let alternatives: [String]
        if resolution != .native {
            alternatives = [DSResolution.coreName]
        } else if writableSlot2 {
            alternatives = [DSResolution.coreName, Slot2Cartridge.legacySaveCore]
        } else {
            alternatives = [ROMPlatform.dsClockCore, ROMPlatform.nds.coreName].compactMap { $0 }
        }
        return try core(preferred: ROMPlatform.dsUnifiedCore, alternatives: alternatives)
    }

    func writableSlot2Core() throws -> URL {
        try dsCore(resolution: .native, writableSlot2: true)
    }

    func threeDSVulkanRenderer() -> (core: URL, driver: URL)? {
        guard let core = try? core(ROMPlatform.azaharUnifiedCore) else { return nil }
        let packagedDriver = Bundle.main.privateFrameworksURL?.appending(path: "libMoltenVK.dylib")
        let developmentDriver = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "dist/Engines/Azahar.app/Contents/Frameworks/libMoltenVK.dylib")
        guard let driver = [packagedDriver, developmentDriver].compactMap({ $0 })
            .first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else { return nil }
        return (core, driver)
    }
}

import CoreGraphics
import CryptoKit
import Foundation
import ModernPlatforms
import RetroBridge
import ROMCatalog
import StudioCoreSupport

enum MacLaunchError: Error, Equatable, Sendable {
    case printerRequiresGameBoy
    case unsupportedGameBoyModel
    case incompatibleLinkCable
    case infraredRequiresGameBoyColor
    case wirelessRequiresGameBoyAdvance
    case invalidEReaderOpponent
    case requiresJapaneseEReader
    case requiresExternalEmulator
    case missingCore(name: String)
    case missingDSAccessoryCore
    case unsupportedEReaderCore
    case installedThreeDSProgramMismatch
    case pocketWalkerConnectionFailed
}

/// Prepares one desktop session before any of its state is published to the player.
struct MacGameLaunch: Sendable {
    let game: Game
    let paths: StudioPaths
    let link: CableLinkRequest?
    let printer: Bool
    let dsLink: DSLinkPlayer?
    let pocketWalker: PocketWalkerConnection?
    let retainedGBSaveLock: SaveProfileAccess?

    struct DSPaths: Sendable {
        let core: URL
        let system: URL
        let saves: URL
        let resolution: DSResolution
        let customDNS: DSNetworkDNS?
    }

    struct Selection: Sendable {
        let program: URL
        let model: GameBoyModel
        let cable: LinkCable?
        let linkSeeds: [UInt32: Data]
        let usesStandaloneDSCore: Bool
        let resolution: DSResolution
        let readerCore: URL?
        let dsAccessoryCore: URL?
        let coreName: String
        let enhanced: URL?
        let primarySave: URL
        let usesProgramOverrides: Bool
        let readerSave: URL?
        let directory: URL
        let soloDS: Bool
        let managedSlot2: Slot2Cartridge?
        let adoptedDS: Bool
        let transferSession: Bool
        let preparedDSLink: Bool
        let digest: SHA256.Digest?
        let updateID: String?
        let updateIdentified: Bool
        let cartridgeDigest: String?
        let requestedThreeDSResolution: AzaharVulkanResolution
    }

    struct BootFrame: Sendable {
        let image: MacCoreSession.DisplayFrame?
        let samples: [Int16]
        let printStrips: [MacCoreSession.PrinterStrip]
        let metalEnabled: Bool
        let failure: String?

        init(session: MacCoreSession, printer: Bool, prefersSharedMetal: Bool, openGLMetalEnabled: Bool,
             prefersSoftwareMetal: Bool,
             performance: EmulationPerformance?) {
            self = session.access { core in
                CoreFrameExecution.apply(EmulationInput(), to: core)
                if let failure = CoreFrameExecution.run(core, performance: performance) {
                    let error = failure.diagnostic ?? "内核运行时出错。"
                    return BootFrame(image: nil, samples: [], printStrips: [], metalEnabled: false, failure: error)
                }
                let mode: MacCoreSession.DisplayMode
                if openGLMetalEnabled { mode = .openGLMetal }
                else if prefersSoftwareMetal { mode = .softwareMetal }
                else { mode = .raster }
                let frame = session.displayFrame(from: core, after: nil, mode: mode, performance: performance)
                let metalEnabled = openGLMetalEnabled ? rb_opengl_metal_delivery_enabled(core)
                    : prefersSharedMetal && rb_set_vulkan_metal_delivery(core, true)
                return BootFrame(image: frame, samples: MacCoreSession.copyAudio(from: core),
                                 printStrips: printer ? MacCoreSession.drainPrinter(from: core) : [],
                                 metalEnabled: metalEnabled, failure: nil)
            }
        }

        private init(image: MacCoreSession.DisplayFrame?, samples: [Int16], printStrips: [MacCoreSession.PrinterStrip],
                     metalEnabled: Bool, failure: String?) {
            self.image = image
            self.samples = samples
            self.printStrips = printStrips
            self.metalEnabled = metalEnabled
            self.failure = failure
        }
    }

    struct Prepared: Sendable {
        let session: MacCoreSession
        let access: [SaveProfileAccess]
        let compatibility: StateCompatibility
        let dsPaths: DSPaths?
        let replaySystemID: String?
        let networkID: String?
        let networkDNS: DSNetworkDNS?
        let romID: String
        let alternateThreeDSROMIDs: Set<String>
        let threeDSResolution: AzaharVulkanResolution
        let threeDSTexturePackActive: Bool
        let prefersSoftwareMetal: Bool
        let supportsMBC3BatteryExchange: Bool
        let supportsSnapshots: Bool
        let cartridgeSaves: MacBatterySession
        let cheatFile: URL?
        let cheats: [GameCheat]
        let slots: [SnapshotStore.SlotPreview]
        let alternateSlots: [SnapshotStore.SlotPreview]
        let status: String?
        let performance: EmulationPerformance?
        let bootFrame: BootFrame
        let dsLinkBatterySize: Int?
    }

    func preflight() throws -> Selection {
        let program: URL
        if game.platform == .threeDS {
            if let installed = game.threeDSInstalledApplication {
                program = try installed.program(in: paths.azaharBuiltInSDCard(for: game))
            } else {
                try ModernLauncher.checkThreeDSLaunch(game.url)
                program = game.url
            }
        } else {
            program = game.url
        }
        if printer, link != nil || (game.platform != .gb && game.platform != .gbc) {
            throw MacLaunchError.printerRequiresGameBoy
        }
        let model = link == nil && !printer ? game.gameBoyModel : .automatic
        if model != .automatic, !GameBoyModel.available(for: game).contains(model) {
            throw MacLaunchError.unsupportedGameBoyModel
        }
        let cable: LinkCable?
        if let link {
            guard let supported = game.platform.cable, supported == link.opponent.platform.cable else {
                throw MacLaunchError.incompatibleLinkCable
            }
            if link.infraredOnly, game.platform != .gbc || link.opponent.platform != .gbc {
                throw MacLaunchError.infraredRequiresGameBoyColor
            }
            if link.wirelessAdapter, supported != .gameBoyAdvance {
                throw MacLaunchError.wirelessRequiresGameBoyAdvance
            }
            if link.eReader {
                guard supported == .gameBoyAdvance, EReaderCartridge.canLink(link.opponent),
                      !link.wirelessAdapter, game.id != link.opponent.id else {
                    throw MacLaunchError.invalidEReaderOpponent
                }
                guard EReaderCartridge.canLink(link.opponent, to: game) else {
                    throw MacLaunchError.requiresJapaneseEReader
                }
            }
            cable = supported
        } else {
            cable = nil
        }
        let linkSeeds = try readLinkSeeds(link)
        let usesStandaloneDSCore = game.platform == .ds && dsLink == nil && pocketWalker == nil
        let resolution = usesStandaloneDSCore ? game.dsResolution : .native
        let dsAccessoryCore: URL? = if let dsLink {
            try DSAccessoryCores(paths: paths).require(dsLink.usesDownloadPlay ? .downloadPlay : .link)
        } else if pocketWalker != nil {
            try DSAccessoryCores(paths: paths).require(.pocketWalker)
        } else { nil }
        let singleCore = printer ? LinkCable.gameBoy.coreName : game.platform.core
        guard let coreName = cable?.coreName ?? singleCore else {
            throw MacLaunchError.requiresExternalEmulator
        }
        let enhanced = dsAccessoryCore == nil && !usesStandaloneDSCore && coreName == game.platform.core
            ? paths.enhancedCore(for: game.platform.romPlatform) : nil
        let readerCore = cable == nil && EReaderCartridge.isReader(game)
            ? try EReaderCartridge.soloCore(in: paths, enhanced: enhanced) : nil
        let primarySave = paths.gameDirectory(game)
        let usesProgramOverrides = game.platform == .threeDS && ThreeDSFile.hasProgramOverrides(at: program)
        let readerSave = link.flatMap { request in
            request.eReader && EReaderCartridge.sharesGameSave(game) ? paths.gameDirectory(request.opponent) : nil
        }
        let directory: URL
        if let dsLink {
            directory = dsLink.saves
        } else if let link, let cable {
            directory = paths.linkDirectory(cable, game, with: link.opponent)
        } else {
            directory = paths.gameDirectory(game)
        }
        let soloDS = game.platform == .ds && dsLink == nil
        let slot2 = usesStandaloneDSCore ? game.slot2 : nil
        let managedSlot2 = slot2?.pair != nil ? slot2 : nil
        let adoptedDS = soloDS && managedSlot2 == nil && game.dsSaveProfile != nil
        let transferSession = dsLink?.usesDownloadPlay == true
        let preparedDSLink = dsLink?.requiresPreparedSaves == true
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.system, withIntermediateDirectories: true)
        let digest = link == nil ? try fingerprint(program) : nil
        if let installed = game.threeDSInstalledApplication,
           digest?.map({ String(format: "%02x", $0) }).joined() != installed.programHash {
            throw MacLaunchError.installedThreeDSProgramMismatch
        }
        var updateID: String?
        var updateIdentified = true
        if game.platform == .threeDS, let titleID = game.threeDSBaseTitleID {
            do {
                let store = ThreeDSUpdateStore(sdCard: paths.azaharBuiltInSDCard(for: game), baseTitleID: titleID)
                if let active = try store.activeVersion() {
                    updateID = active.fingerprint
                    updateIdentified = updateID != nil
                }
            } catch { updateIdentified = false }
        }
        let requestedThreeDSResolution = game.threeDSResolution
        let cartridgeDigest = try slot2.map {
            try fingerprint($0.rom).description
        }
        if let cartridge = slot2, link == nil {
            try FileManager.default.createDirectory(at: paths.slot2Directory(game, cartridge: cartridge), withIntermediateDirectories: true)
        }
        return Selection(program: program, model: model, cable: cable, linkSeeds: linkSeeds,
                         usesStandaloneDSCore: usesStandaloneDSCore, resolution: resolution, readerCore: readerCore,
                         dsAccessoryCore: dsAccessoryCore, coreName: coreName, enhanced: enhanced, primarySave: primarySave,
                         usesProgramOverrides: usesProgramOverrides, readerSave: readerSave, directory: directory,
                         soloDS: soloDS, managedSlot2: managedSlot2, adoptedDS: adoptedDS,
                         transferSession: transferSession, preparedDSLink: preparedDSLink, digest: digest,
                         updateID: updateID, updateIdentified: updateIdentified, cartridgeDigest: cartridgeDigest,
                         requestedThreeDSResolution: requestedThreeDSResolution)
    }

    func prepare(_ selection: Selection, allowSharedMetal: Bool, allowMetal: Bool) throws -> Prepared {
        let program = selection.program
        let model = selection.model
        let cable = selection.cable
        let linkSeeds = selection.linkSeeds
        let usesStandaloneDSCore = selection.usesStandaloneDSCore
        let resolution = selection.resolution
        let readerCore = selection.readerCore
        let coreName = selection.coreName
        let enhanced = selection.enhanced
        let primarySave = selection.primarySave
        let readerSave = selection.readerSave
        let directory = selection.directory
        let soloDS = selection.soloDS
        let managedSlot2 = selection.managedSlot2
        let adoptedDS = selection.adoptedDS
        let transferSession = selection.transferSession
        let preparedDSLink = selection.preparedDSLink
        let digest = selection.digest
        let updateID = selection.updateID
        let updateIdentified = selection.updateIdentified
        let cartridgeDigest = selection.cartridgeDigest
        let requestedThreeDSResolution = selection.requestedThreeDSResolution
        let dsSystem = paths.dsSystemProfile
        let customDNS = soloDS && pocketWalker == nil ? dsSystem.customDNS : nil
        let systemDirectory: URL
        if let dsLink {
            systemDirectory = dsLink.system
        } else if let customDNS {
            systemDirectory = try dsSystem.networkWorkingDirectory(for: customDNS, language: game.dsFirmwareLanguage)
        } else if game.platform == .ds {
            systemDirectory = try dsSystem.workingDirectory(language: game.dsFirmwareLanguage)
        } else {
            systemDirectory = paths.system
        }
        var access: [SaveProfileAccess] = []
        if link != nil { access.append(try SaveProfileAccess(directory)) }
        var clockSeedAccess: [SaveProfileAccess] = []
        defer { withExtendedLifetime(clockSeedAccess) {} }
        if let link, readerSave == nil {
            let players: [(id: UInt32, game: Game, file: String)] = [
                (0, game, "Player 1.sav"), (3, link.opponent, "Player 2.sav"),
            ]
            let roots = Set(players.compactMap { player -> URL? in
                guard linkSeeds[player.id] == nil else { return nil }
                let target = directory.appending(path: player.file)
                let exists = FileManager.default.fileExists(atPath: target.path)
                if cable == .gameBoy {
                    guard !exists, ClassicRTC.containsMBC3Timer(player.game.url) else { return nil }
                } else if exists {
                    let size = (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                    guard size == ClassicBattery.gbaLinkSize else { return nil }
                }
                return paths.gameDirectory(player.game)
            })
            for root in roots.sorted(by: { $0.path < $1.path }) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                clockSeedAccess.append(try SaveProfileAccess(root))
            }
            if cable == .gameBoy {
                for root in roots {
                    if let player = players.first(where: { paths.gameDirectory($0.game) == root }) {
                        try GameBoyBatteryImport.recover(for: player.game, paths: paths)
                    }
                }
            }
        }
        if let readerSave {
            access += try [primarySave, readerSave].sorted { $0.path < $1.path }.map { folder in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return try SaveProfileAccess(folder)
            }
        } else if (game.platform.cable != nil && link == nil) || soloDS || game.platform == .threeDS {
            access.append(try retainedGBSaveLock ?? SaveProfileAccess(primarySave))
        }
        if game.platform.cable == .gameBoy, link == nil {
            try GameBoyBatteryImport.recover(for: game, paths: paths)
        }
        if customDNS != nil || (soloDS && game.dsFirmwareLanguage != .firmware) {
            do { access.append(try SaveProfileAccess(systemDirectory)) }
            catch { throw StudioError("无法访问 DS 系统工作资料，或另一会话仍在使用这套资料。") }
        }
        let texturePack = game.threeDSTexturePackEnabled ? ThreeDSTexturePack(for: game, paths: paths) : nil
        let hasTexturePack = texturePack?.installedDirectory != nil
        let useTextures = hasTexturePack && texturePack?.isUsable() == true
        let vulkan = game.platform == .threeDS && (requestedThreeDSResolution != .native || useTextures)
            ? paths.threeDSVulkanRenderer() : nil
        let prefersSharedMetal = allowSharedMetal && vulkan != nil && MetalGamePipeline.shared != nil
        let core = try vulkan?.core ?? readerCore ?? selection.dsAccessoryCore ?? enhanced ??
            (usesStandaloneDSCore ? paths.dsCore(resolution: resolution, writableSlot2: game.slot2?.hasSave == true)
                                   : paths.core(coreName))
        let coreFingerprint = link == nil && dsLink == nil ? try fingerprint(core) : nil
        let coreDigest = coreFingerprint?.description ?? ""
        let dsLaunch = game.platform == .ds
            ? DSPaths(core: core, system: systemDirectory, saves: directory, resolution: resolution, customDNS: customDNS)
            : nil
        let targets: [(id: UInt32, url: URL)]
        if readerSave != nil, let link {
            targets = [(0, paths.classicBatteryURL(game)), (3, paths.classicBatteryURL(link.opponent))]
        } else if link != nil {
            targets = [(0, directory.appendingPathComponent("Player 1.sav")),
                       (1, directory.appendingPathComponent("Player 1.rtc")),
                       (3, directory.appendingPathComponent("Player 2.sav")),
                       (4, directory.appendingPathComponent("Player 2.rtc"))]
        } else {
            let battery: URL
            if let managedSlot2 {
                battery = paths.slot2DSSave(game, cartridge: managedSlot2)
            } else if soloDS {
                battery = paths.dsBatteryURL(game)
            } else if game.platform.cable != nil {
                battery = paths.classicBatteryURL(game)
            } else {
                battery = directory.appending(path: "Game.sav")
            }
            let clock = game.platform.cable == .gameBoy
                ? paths.classicClockURL(game, printer: printer)
                : directory.appending(path: "Clock.rtc")
            targets = [(0, battery), (1, clock)]
        }
        let corePath = core.path
        let romPath = game.url.path
        let programPath = program.path
        let systemPath = systemDirectory.path
        let savePath = directory.path
        let load: @Sendable (inout [CChar]) throws -> OpaquePointer?
        if let link, let cable {
            let opponent = link.opponent.url.path
            switch cable {
            case .gameBoy:
                if link.infraredOnly {
                    load = { rb_create_with_gbc_infrared(corePath, romPath, opponent, systemPath, savePath, &$0, $0.count) }
                } else {
                    load = { rb_create_with_gb_link(corePath, romPath, opponent, systemPath, savePath, &$0, $0.count) }
                }
            case .gameBoyAdvance:
                if link.wirelessAdapter {
                    load = { rb_create_with_gba_wireless(corePath, romPath, opponent, systemPath, savePath, &$0, $0.count) }
                } else {
                    load = { rb_create_with_gba_link(corePath, romPath, opponent, systemPath, savePath, &$0, $0.count) }
                }
            }
        } else if let dsLink, dsLink.usesDownloadPlay {
            let receiver = dsLink.role == 2
            let language = game.dsFirmwareLanguage.coreOption
            load = { error in
                var diagnostic = RBDSLaunchDiagnostic()
                let core = rb_create_ds_transfer_with_diagnostic(corePath, romPath, systemPath, savePath,
                                                                 receiver, true, language, &diagnostic, &error, error.count)
                return try Self.checkDSCore(core, diagnostic: diagnostic, error: error)
            }
        } else if let dsLaunch {
            let slot = usesStandaloneDSCore ? game.slot2 : nil
            if soloDS, let slot, slot.hasSave {
                try Slot2PairedSaves.prepareCartridgeSave(paths: paths, host: game, cartridge: slot)
            }
            let save = slot.flatMap { $0.hasSave ? paths.slot2Save(game, cartridge: $0) : nil }
            load = Self.dsCoreLoader(game, paths: dsLaunch, gba: slot?.rom, gbaSave: save,
                                     forceInterpreter: selection.dsAccessoryCore != nil)
        } else if let vulkan {
            let driver = vulkan.driver.path
            let scale = UInt32(requestedThreeDSResolution.rawValue)
            let textures = useTextures
            load = {
                rb_create_3ds_with_presentation(corePath, programPath, systemPath, savePath,
                                                 driver, scale, textures, false, prefersSharedMetal, &$0, $0.count)
            }
        } else if let coreModel = model.coreOption {
            let border = model == .superGameBoy
            load = { rb_create_game_boy(corePath, romPath, systemPath, savePath, coreModel, border, &$0, $0.count) }
        } else {
            load = { rb_create(corePath, programPath, systemPath, savePath, &$0, $0.count) }
        }
        let screenLayout: CPUFrame.Layout = switch (game.platform, link != nil) {
        case (.gb, true), (.gbc, true): .sideBySide(width: 160, height: 144)
        case (.gba, true): .sideBySide(width: 240, height: 160)
        case (.ds, _): .stackedDS
        case (.threeDS, _): .stackedThreeDS
        default: .single
        }
        let newSession: MacCoreSession
        do {
            newSession = try MacCoreSession.open(screenLayout: screenLayout) { error in
                if let pocketWalker { return try pocketWalker.withCartridge { try load(&error) } }
                return try load(&error)
            }
        } catch let error as MacCoreSession.OpenError {
            if game.platform == .ds, let issue = DSBootIssue(coreDiagnostic: error.diagnostic) { throw issue }
            throw StudioError(error.diagnostic)
        }
        if game.platform == .ds {
            let hostClock = game.dsClock == .mac
            _ = newSession.access { rb_set_ds_host_clock($0, hostClock) }
        }
        var validatedSaves: [UInt32: Data] = [:]
        do {
            if printer { try GameBoyPrinterController.connectForLaunch(in: newSession) }
            if let pocketWalker, !pocketWalker.cartridgeReady || !pocketWalker.accessoryReady {
                throw MacLaunchError.pocketWalkerConnectionFailed
            }
            if link?.eReader == true, newSession.access({ rb_ereader_pending($0, 1) }) < 0 {
                throw MacLaunchError.unsupportedEReaderCore
            }
            if readerSave != nil, let link {
                for (id, url) in targets {
                    let player = id == 0 ? game : link.opponent
                    guard player.classicSaveProfile != nil || FileManager.default.fileExists(atPath: url.path) else { continue }
                    guard let battery = storedClassicBattery(url, platform: player.platform,
                                                             size: newSession.access({ rb_memory_size($0, id) })),
                          newSession.access({ battery.write(to: $0, id: id) }) else {
                        throw StudioError("玩家 \(id == 0 ? 1 : 2) 的普通存档与联机内核不匹配。")
                    }
                    validatedSaves[id] = battery.stored
                }
            }
            if link == nil, game.platform.cable != nil, game.classicSaveProfile != nil, let battery = targets.first?.url {
                guard let save = storedClassicBattery(battery, platform: game.platform,
                                                       size: newSession.access({ rb_memory_size($0, 0) })),
                      newSession.access({ save.write(to: $0, id: 0) }) else {
                    throw StudioError("「\(game.title)」选用的联机存档缺失或大小不匹配。")
                }
                validatedSaves[0] = save.stored
            }
            if (transferSession || preparedDSLink || adoptedDS || managedSlot2 != nil), let battery = targets.first?.url {
                let failure = StudioError("「\(game.title)」的游戏内存档缺失或大小不匹配。")
                let size = newSession.access { rb_memory_size($0, 0) }
                let restore = CartridgeSaveRestore(expectedSize: size, isGameBoyAdvance: false)
                let save: CartridgeSaveRestore.Prepared?
                do { save = try restore.readIfPresent(battery) }
                catch { throw failure }
                if let save {
                    guard newSession.access({ save.write(to: $0, id: 0) }) else { throw failure }
                    validatedSaves[0] = save.stored
                } else if adoptedDS || managedSlot2?.pair?.dsHadSave == true {
                    throw failure
                }
            }
            // Validate both players' imports before creating backups or replacing any live save.
            for (id, url) in targets {
                guard let bytes = linkSeeds[id] else { continue }
                let size = newSession.access { rb_memory_size($0, id) }
                let platform = id == 0 ? game.platform : link?.opponent.platform ?? game.platform
                let restore = CartridgeSaveRestore(expectedSize: size, isGameBoyAdvance: platform == .gba)
                guard let save = restore.prepare(bytes) else {
                    let player = id == 0 ? 1 : 2
                    let explanation = size > 0 ? "请选择 \(size) 字节的游戏内存档。" : "这款游戏没有可导入的卡带存档。"
                    throw StudioError("玩家 \(player) 的存档不匹配。\(explanation)")
                }
                guard newSession.access({ save.write(to: $0, id: id) }) else {
                    throw StudioError("无法载入 \(url.lastPathComponent)。")
                }
            }
            for (id, url) in targets where linkSeeds[id] != nil && FileManager.default.fileExists(atPath: url.path) {
                let backup = url.deletingPathExtension().appendingPathExtension("before-import.sav")
                try Data(contentsOf: url).write(to: backup, options: .atomic)
            }
        } catch {
            newSession.close()
            withExtendedLifetime(access) {}
            throw error
        }
        let libraryVersion = newSession.metadata.libraryVersion
        let native = newSession.metadata.nativeCoreContract
        let compatibleStock: String?
        if enhanced != nil, game.platform.cable != nil, let libraryVersion,
           StateCompatibility.usesReversibleMGBABuild(libraryVersion, native: native),
           let stock = try? paths.core("mgba_libretro.dylib") {
            compatibleStock = StateCompatibility.verifiedStockMGBABuild(at: stock)
        } else {
            compatibleStock = nil
        }
        let verifiedDSClock = game.platform == .ds && resolution == .native &&
            StateCompatibility.verifiedDSClockBuild(at: core, buildID: coreDigest)
        let provenance = coreFingerprint.flatMap { fingerprint in
            CoreArtifactProvenance.verified(at: core, digest: fingerprint)
        }
        let stateFormat = provenance?.portableStateFormat(native: native)
        let stateCompatibility = StateCompatibility(
            buildID: coreDigest, platform: game.platform, dsResolution: resolution,
            libraryVersion: libraryVersion, enhanced: enhanced != nil, pinnedStockMGBA: compatibleStock,
            verifiedDSClock: verifiedDSClock, stateFormat: stateFormat,
            reviewedDSReplayCore: provenance?.reviewedDSReplayCore,
            verifiedUnifiedAzaharSoftware: vulkan == nil && core.lastPathComponent == ROMPlatform.azaharUnifiedCore &&
                stateFormat == .azahar,
            native: native
        )
        let snapshotDSNetworkID = customDNS.map { _ in systemDirectory.lastPathComponent }
        let dsLanguageID = game.platform == .ds ? game.dsFirmwareLanguage.coreOption.map { "DS language \($0)" } : nil
        let romID = [digest?.description ?? "", cartridgeDigest, updateID, model.stateKey, snapshotDSNetworkID, dsLanguageID]
            .compactMap { $0 }.joined(separator: "/")
        var alternateThreeDSROMIDs = Set<String>()
        if stateCompatibility.allowsThreeDSROMRebind, !selection.usesProgramOverrides, let digest,
           let identity = game.threeDSBackupIdentity {
            let isCompressed = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
            let peers = identity.alternateDigests(current: digest.description, isCompressed: isCompressed)
            alternateThreeDSROMIDs = Set(peers.map { digest in
                updateID.map { "\(digest)/\($0)" } ?? digest
            })
        }
        let texturePackActive = vulkan != nil && useTextures
        let supportsMBC3BatteryExchange = game.platform.cable == .gameBoy && link == nil && !printer &&
            newSession.access({ rb_memory_size($0, 1) }) == ClassicRTC.Format.mgba.byteCount && ClassicRTC.containsMBC3Timer(game.url)
        let supportsSnapshots = link == nil && dsLink == nil && pocketWalker == nil && !printer &&
            updateIdentified && newSession.metadata.supportsSnapshots
        let replaySystemID = supportsSnapshots && game.slot2 == nil && [.gb, .gbc, .gba, .ds].contains(game.platform)
            ? replaySystemIdentity(game, directory: systemDirectory, resolution: resolution) : nil
        var status: String?
        if !updateIdentified {
            status = "无法识别已安装的 3DS 更新，即时存读档和作弊码已停用。"
        } else if hasTexturePack && !texturePackActive {
            status = useTextures ? "此构建缺少 3DS Vulkan，材质包暂未启用。" : "材质包有损坏或配置无效，本次未启用。"
        }
        var cartridgeSaves = MacBatterySession()
        cartridgeSaves.start(targets: targets, previous: validatedSaves, isGameBoyAdvance: game.platform == .gba)
        if game.platform == .gba {
            for (id, bytes) in validatedSaves.merging(linkSeeds, uniquingKeysWith: { _, seed in seed }) {
                cartridgeSaves.updateGBAClock(ClassicBattery.gbaClock(in: bytes), id: id, in: newSession)
            }
        }
        var seededBatteries: Set<UInt32> = []
        for (id, url) in targets where linkSeeds[id] == nil && readerSave == nil && validatedSaves[id] == nil {
            let size = newSession.access { rb_memory_size($0, id) }
            guard size > 0 else { continue }
            let player = id < 3 ? game : link?.opponent ?? game
            let isBattery = id == 0 || id == 3
            let isGameBoyAdvanceBattery = isBattery && player.platform == .gba
            let restore = CartridgeSaveRestore(expectedSize: size, isGameBoyAdvance: isGameBoyAdvanceBattery)
            let existing: CartridgeSaveRestore.Prepared?
            do {
                existing = try restore.readIfPresent(url, followsSymbolicLinks: true)
            } catch CartridgeSaveFile.Issue.invalidLength, CartridgeSaveRestore.Issue.incompatibleMemory {
                status = "存档大小与此内核不匹配：\(url.lastPathComponent)"
                cartridgeSaves.incompatible.insert(id)
                continue
            } catch {
                status = "无法读取存档：\(url.lastPathComponent)"
                cartridgeSaves.incompatible.insert(id)
                continue
            }
            let seed: Data?
            if existing != nil {
                seed = nil
            } else if isBattery, (link != nil || dsLink != nil), !transferSession, !preparedDSLink {
                seed = soloSave(for: player, size: size)
            } else if !isBattery, cable == .gameBoy, seededBatteries.contains(id - 1),
                      ClassicRTC.containsMBC3Timer(player.url) {
                seed = classicClockSeed(for: player, printer: false, to: .sameBoy, useActiveClock: true, status: &status)
            } else if link == nil, game.platform.cable == .gameBoy, game.classicSaveProfile != nil,
                      ClassicRTC.containsMBC3Timer(game.url) {
                seed = classicClockSeed(for: game, printer: printer, to: printer ? .sameBoy : .mgba,
                                        useActiveClock: false, status: &status)
            } else {
                seed = nil
            }
            guard let bytes = existing?.stored ?? seed else { continue }
            if let save = existing ?? restore.prepare(bytes), newSession.access({ save.write(to: $0, id: id) }) {
                if isGameBoyAdvanceBattery {
                    let clock = save.gbaClock
                    if clock == nil, cable == .gameBoyAdvance, existing?.stored.count == ClassicBattery.gbaLinkSize {
                        // Older link saves contain Flash only. Keep that progress and seed just the clock.
                        let soloClock = soloSave(for: player, size: size).flatMap(ClassicBattery.gbaClock(in:))
                        cartridgeSaves.updateGBAClock(soloClock, id: id, in: newSession, preserveUnrecognized: false)
                    } else {
                        cartridgeSaves.updateGBAClock(clock, id: id, in: newSession)
                    }
                }
                if existing != nil { cartridgeSaves.lastWritten[id] = bytes }
                else if isBattery { seededBatteries.insert(id) }
            } else {
                status = "存档大小与此内核不匹配：\(url.lastPathComponent)"
                cartridgeSaves.incompatible.insert(id)
            }
        }
        var cheatFile: URL?
        var cheats: [GameCheat] = []
        if let digest, updateIdentified, newSession.metadata.supportsCheats {
            let identity = digest.map { String(format: "%02x", $0) }.joined()
            let versionedIdentity = updateID.map { "\(identity)-\($0)" } ?? identity
            let file = directory.appending(path: "Cheats", directoryHint: .isDirectory)
                .appending(path: "\(versionedIdentity).json")
            cheatFile = file
            cheats = Self.loadCheats(from: file, in: newSession, status: &status)
        }
        let locations = SnapshotLocations(paths: paths, game: game, gameBoyModel: model,
                                          updateID: updateID, networkID: snapshotDSNetworkID)
        let slots = supportsSnapshots
            ? locations.previews(compatibility: stateCompatibility, acceptedROMs: [romID], alternateThreeDSBackup: false) : []
        let alternateSlots = supportsSnapshots
            ? locations.previews(compatibility: stateCompatibility, acceptedROMs: alternateThreeDSROMIDs,
                                 alternateThreeDSBackup: true) : []
        let performance = EmulationPerformance.configured()
        let softwareThreeDS = game.platform == .threeDS && vulkan == nil
        let usesSoftwareFrames = game.platform.cable != nil || (soloDS && resolution == .native) || softwareThreeDS
        let prefersSoftwareMetal = allowMetal && link == nil && dsLink == nil && pocketWalker == nil &&
            !printer && selection.readerCore == nil && usesSoftwareFrames &&
            MetalGamePipeline.shared != nil
        if prefersSoftwareMetal {
            newSession.access {
                rb_enable_software_frame_leases($0)
                if softwareThreeDS { _ = rb_set_software_3ds_anaglyph_atlas($0, true) }
            }
        }
        let prefersOpenGLMetal = allowMetal && soloDS && pocketWalker == nil && resolution != .native &&
            MetalGamePipeline.shared != nil
        let openGLMetalEnabled = prefersOpenGLMetal && newSession.access { rb_set_opengl_metal_delivery($0, true) }
        let bootFrame = BootFrame(session: newSession, printer: printer, prefersSharedMetal: prefersSharedMetal,
                                  openGLMetalEnabled: openGLMetalEnabled, prefersSoftwareMetal: prefersSoftwareMetal,
                                  performance: performance)
        if let failure = bootFrame.failure, link != nil || dsLink != nil || pocketWalker != nil {
            newSession.close()
            withExtendedLifetime(access) {}
            throw StudioError(failure)
        }
        let dsLinkBatterySize = dsLink != nil ? newSession.access { rb_memory_size($0, 0) } : nil
        return Prepared(session: newSession, access: access, compatibility: stateCompatibility,
                        dsPaths: dsLaunch, replaySystemID: replaySystemID, networkID: snapshotDSNetworkID,
                        networkDNS: customDNS, romID: romID, alternateThreeDSROMIDs: alternateThreeDSROMIDs,
                        threeDSResolution: vulkan == nil ? .native : requestedThreeDSResolution,
                        threeDSTexturePackActive: texturePackActive,
                        prefersSoftwareMetal: prefersSoftwareMetal,
                        supportsMBC3BatteryExchange: supportsMBC3BatteryExchange, supportsSnapshots: supportsSnapshots,
                        cartridgeSaves: cartridgeSaves, cheatFile: cheatFile, cheats: cheats,
                        slots: slots, alternateSlots: alternateSlots, status: status,
                        performance: performance, bootFrame: bootFrame, dsLinkBatterySize: dsLinkBatterySize)
    }

    static func dsCoreLoader(_ game: Game, paths: DSPaths, gba: URL? = nil, gbaSave: URL? = nil,
                             forceInterpreter: Bool = false)
        -> @Sendable (inout [CChar]) throws -> OpaquePointer? {
        let core = paths.core.path, rom = game.url.path, system = paths.system.path, saves = paths.saves.path
        let cartridge = gba?.path, cartridgeSave = gbaSave?.path
        let interpreter = forceInterpreter || game.preferredDSInterpreter == true
        let resolution = UInt32(paths.resolution.rawValue)
        let dns = paths.customDNS?.address, language = game.dsFirmwareLanguage.coreOption
        return { error in
            var diagnostic = RBDSLaunchDiagnostic()
            let session = rb_create_ds_with_diagnostic(core, rom, cartridge, cartridgeSave, system, saves,
                                                       interpreter, resolution, dns, language, &diagnostic, &error, error.count)
            return try checkDSCore(session, diagnostic: diagnostic, error: error)
        }
    }

    private static func checkDSCore(_ session: OpaquePointer?, diagnostic: RBDSLaunchDiagnostic,
                                    error: [CChar]) throws -> OpaquePointer? {
        if session == nil, let failure = DSNativeLaunchFailure(diagnostic, legacyDiagnostic: String(cString: error)) {
            throw failure
        }
        return session
    }

    private func fingerprint(_ url: URL) throws -> SHA256.Digest {
        SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func replaySystemIdentity(_ game: Game, directory: URL, resolution: DSResolution) -> String {
        let settings: [String] = switch game.platform {
        case .gb, .gbc: ["gb_bios.bin", "gbc_bios.bin", "sgb_bios.bin"]
        case .gba: ["gba_bios.bin"]
        case .ds: []
        default: []
        }
        let fingerprints = settings.map { name in
            (try? fingerprint(directory.appending(path: name)).description) ?? "missing"
        }
        // melonDS rewrites the working firmware or creates a Wi-Fi file on normal exit. The
        // profile directory identifies the original system images and survives those writes.
        let profile = game.platform == .ds ? directory.lastPathComponent : ""
        var parts = [game.preferredDSInterpreter == true ? "interpreter" : "default", profile] + fingerprints
        if game.platform == .ds, resolution != .native { parts.append("OpenGL-\(resolution.rawValue)") }
        return SHA256.hash(data: Data(parts.joined(separator: "/").utf8)).description
    }

    private func readLinkSeeds(_ request: CableLinkRequest?) throws -> [UInt32: Data] {
        guard let request else { return [:] }
        var seeds: [UInt32: Data] = [:]
        let files: [(UInt32, URL?)] = [(0, request.firstSave), (3, request.secondSave)]
        for (id, source) in files {
            guard let source else { continue }
            let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize,
                  (1...ClassicBattery.gbaClockedSize).contains(size) else {
                throw StudioError("请选择有效的卡带游戏内存档。")
            }
            let data = try Data(contentsOf: source)
            guard data.count == size else {
                throw StudioError("存档文件大小发生了变化，请重新选择。")
            }
            seeds[id] = data
        }
        return seeds
    }

    private func soloSave(for game: Game, size: Int) -> Data? {
        let url = game.platform == .ds ? paths.dsBatteryURL(game) : paths.classicBatteryURL(game)
        return storedClassicBattery(url, platform: game.platform, size: size)?.stored
    }

    private func classicClockSeed(for game: Game, printer: Bool, to format: ClassicRTC.Format,
                                  useActiveClock: Bool, status: inout String?) -> Data? {
        let active = paths.classicClockURL(game, printer: printer)
        let legacy = paths.classicClockURL(game, printer: printer, legacy: true)
        let sourceFormat: ClassicRTC.Format = printer ? .sameBoy : .mgba
        for source in useActiveClock ? [active, legacy] : [legacy] {
            do {
                guard let bytes = try CartridgeSaveFile.readIfPresent(source, allowedByteCount: { $0 == sourceFormat.byteCount }) else {
                    continue
                }
                if let converted = ClassicRTC.convert(bytes, from: sourceFormat, to: format) { return converted }
            } catch {
                // An unreadable clock uses the same warning as a malformed one.
            }
            status = "无法载入时钟：\(source.lastPathComponent)"
            return nil
        }
        return nil
    }

    private func storedClassicBattery(_ url: URL, platform: Platform, size: Int) -> CartridgeSaveRestore.Prepared? {
        guard size > 0 else { return nil }
        return try? CartridgeSaveRestore(expectedSize: size, isGameBoyAdvance: platform == .gba).readIfPresent(url)
    }

    private static func loadCheats(from cheatFile: URL, in session: MacCoreSession, status: inout String?) -> [GameCheat] {
        guard FileManager.default.fileExists(atPath: cheatFile.path) else { return [] }
        do {
            let size = try cheatFile.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= 2 * 1024 * 1024 else { throw StudioError("作弊码文件过大。") }
            let previous = try EmulationCheatList.read(GameCheat.self, from: cheatFile)
            return try session.access { core in
                let entries = try MacCheatTransaction.validate(previous, in: core)
                try MacCheatTransaction.apply(entries, to: core)
                return entries
            }
        } catch {
            _ = session.access { rb_clear_cheats($0) }
            status = RuntimeAlerts.cheatLoadMessage(for: error)
            return []
        }
    }

    static func applyCheats(_ entries: [GameCheat], to session: MacCoreSession) throws {
        try session.access { try MacCheatTransaction.apply(entries, to: $0) }
    }

}

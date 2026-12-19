import ModernPlatforms
import ROMCatalog
import SwiftUI

@MainActor
struct StudioGameSheetView: View {
    let game: Game
    let action: StudioSheet.GameAction
    @ObservedObject private var coordinator: StudioCoordinator
    let dsInfrared: DSInfraredSession
    let pocketWalker: PocketWalkerSession
    let wirelessSession: @MainActor (LocalWirelessSession.Console) -> LocalWirelessSession
    let onOpenStandaloneDS: @MainActor (Game) -> Void
    let onDismissDS: @MainActor (Game) -> Void
    let reportError: @MainActor (Error) -> Void

    init(game: Game, action: StudioSheet.GameAction, coordinator: StudioCoordinator,
         dsInfrared: DSInfraredSession, pocketWalker: PocketWalkerSession,
         wirelessSession: @escaping @MainActor (LocalWirelessSession.Console) -> LocalWirelessSession,
         onOpenStandaloneDS: @escaping @MainActor (Game) -> Void,
         onDismissDS: @escaping @MainActor (Game) -> Void,
         reportError: @escaping @MainActor (Error) -> Void) {
        self.game = game
        self.action = action
        _coordinator = ObservedObject(wrappedValue: coordinator)
        self.dsInfrared = dsInfrared
        self.pocketWalker = pocketWalker
        self.wirelessSession = wirelessSession
        self.onOpenStandaloneDS = onOpenStandaloneDS
        self.onDismissDS = onDismissDS
        self.reportError = reportError
    }

    private var library: Library { coordinator.library }

    var body: some View {
        switch action {
        case .cartridgePatch:
            CartridgePatchSheet(game: game) { patch, expected in
                _ = try await coordinator.applyCartridgePatch(patch, to: game, verifying: expected)
            }
        case .cartridgePatchInfo:
            if let receipt = game.patchReceipt { CartridgePatchInfoSheet(title: game.title, receipt: receipt) }
        case .slot2:
            Slot2Sheet(game: game, gbaGames: library.games.filter { $0.platform == .gba }, dataPaths: library.paths) { rom, save, source in
                let action = source.map { Slot2Library.Action.attachManaged(source: $0, host: game) }
                    ?? .attach(rom: rom, save: save, host: game)
                try await coordinator.updateSlot2(action)
            }
        case .slot2Save:
            if let host = library.games.first(where: { $0.id == game.id }) {
                Slot2SaveSheet(host: host, gbaGames: library.games.filter { $0.platform == .gba }) { action in
                    try await coordinator.updateSlot2(action)
                }
            }
        case .cableLink:
            if let cable = game.platform.cable {
                CableLinkSheet(cable: cable, first: game, games: library.games.filter { $0.platform.cable == cable },
                               paths: library.paths, launch: { first, request in
                    try await coordinator.launchCableLink(first, request: request, reportHistoryError: reportError)
                }, adopt: { first, second, sides in
                    try await coordinator.adoptCableSaves(first: first, second: second, sides: sides)
                }, select: library.selectCableSaves)
            }
        case .eReaderLink:
            EReaderLinkSheet(game: game, readers: library.games.filter { EReaderCartridge.canLink($0) }) { reader in
                try await coordinator.launchEReader(game, reader: reader, reportHistoryError: reportError)
            }
        case .dsWireless:
            dsWirelessSheet
        case .dsi:
            if let cartridge = DSiCartridge.inspect(game.url) {
                DSiModeSheet(game: game, profile: DSiGameProfile(game: game, paths: library.paths), cartridge: cartridge) { bootingGame in
                    try await coordinator.launchDSi(game, bootingGame: bootingGame)
                } adopt: {
                    try await coordinator.adoptDSiSave(for: game)
                }
            }
        case .dsInfrared:
            DSInfraredSheet(first: game, games: library.games.filter { $0.platform == .ds },
                            paths: library.paths) { first, second, mode in
                try await coordinator.launchDSLink(first, with: second, session: dsInfrared,
                                                   linkStart: mode, reportHistoryError: reportError)
            } adopt: { first, second, sides in
                try await coordinator.adoptDSLinkSaves(first: first, second: second, sides: sides, session: dsInfrared)
            } selectSaves: { selection, first, second, adoption in
                try await coordinator.selectDSLinkSaves(selection, first: first, second: second,
                                                        adoption: adoption, session: dsInfrared)
            }
        case .dsDownloadPlay:
            let host = library.games.first { $0.id == game.id } ?? game
            DSDownloadPlaySheet(host: host, sources: library.games.filter { $0.platform == .ds && $0.id != host.id },
                                paths: library.paths) { source, fresh in
                try await coordinator.launchDSLink(host, with: source, session: dsInfrared, downloadPlay: true,
                                                   startFresh: fresh, reportHistoryError: reportError)
            } adopt: { source in
                try await coordinator.adoptDSDownloadPlaySaves(host: host, source: source, session: dsInfrared)
            } selectSaves: { source, adoption, selection in
                try await coordinator.selectDSDownloadPlaySaves(selection, host: host, source: source,
                                                                adoption: adoption, session: dsInfrared)
            } migrationChain: { source, adoption in
                library.dsMigrationChain(host: host, source: source, adoption: adoption)
            } selectChain: { source, adoption, selection in
                try await coordinator.selectDSMigrationChain(selection, host: host, source: source,
                                                              adoption: adoption, session: dsInfrared)
            }
        case .pocketWalker:
            PocketWalkerSetup(images: coordinator.pocketWalkerImages(for: game)) { backups in
                try await coordinator.launchPocketWalker(game, backups: backups, session: pocketWalker,
                                                         reportHistoryError: reportError)
            }
        case .switchMods:
            SwitchModsSheet(game: game, ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile,
                            override: coordinator.engineOverride) { engine, title in
                try library.setSwitchModTitleID(title, engine: engine, for: game)
            }
        case .switchInspection:
            let application = ModernLauncher.installedApplication(for: game.switchEngine,
                                                                  override: coordinator.engineOverride(game.switchEngine))
            SwitchFileInspectionSheet(game: game,
                                      application: application,
                                      ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile)
        case .threeDSInspection:
            ThreeDSFileInspectionSheet(game: game)
        case .switchSave:
            SwitchSaveSheet(game: game, libraryGames: library.games, paths: library.paths,
                            engineOverride: coordinator.engineOverride) { title in
                try library.setSwitchSaveTitleID(title, for: game)
            }
        case .switchUpdate:
            SwitchUpdatesSheet(game: game, paths: library.paths, application: coordinator.engineOverride) { title, engine, choices in
                try library.setSwitchUpdates(title: title, engine: engine, choices: choices, for: game)
            }
        case .switchDLC:
            SwitchDLCSheet(game: game, paths: library.paths, application: coordinator.engineOverride) { title, eden in
                try library.setSwitchDLC(title: title, eden: eden, for: game)
            }
        case .threeDSSave:
            ThreeDSSaveSheet(game: game) {
                try await coordinator.discoverThreeDSSaves(for: game)
            } copy: { choices, source, destination, manualSource, manualDestination in
                try await coordinator.copyThreeDSSave(for: game, choices: choices, from: source, to: destination,
                                                       manualSource: manualSource, manualDestination: manualDestination)
            }
        case .threeDSUpdate:
            if let titleID = game.threeDSBaseTitleID {
                ThreeDSUpdateSheet(game: game, titleID: titleID, paths: library.paths,
                                   application: coordinator.engineOverride(.azahar)) {
                    coordinator.runtime.game?.platform == .threeDS || coordinator.gameTransitionInProgress
                }
            }
        case .threeDSTexture:
            if let pack = ThreeDSTexturePack(for: game, paths: library.paths) {
                ThreeDSTexturePackSheet(game: game, pack: pack) { enabled in
                    try library.setThreeDSTexturePackEnabled(enabled, for: game)
                }
            }
        case .localWireless(let console):
            let session = wirelessSession(console)
            LocalWirelessSheet(session: session, first: game,
                               games: library.games.filter { $0.platform == game.platform }) { second, followsContent in
                try await coordinator.launchLocalWireless(game, second, session: session, followsContent: followsContent,
                                                          reportHistoryError: reportError)
            }
        }
    }

    private var dsWirelessSheet: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("DS 本地无线联机").font(.title2.weight(.semibold))
            Text("在 melonDS 中选择 System → Multiplayer → Launch new instance，再在第二个窗口打开另一份 DS 游戏。")
            Text("两个窗口的按键可以在 Config → Input and hotkeys 设置。melonDS 使用自己的游戏内存档。")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { onDismissDS(game) }.keyboardShortcut(.cancelAction)
                Button("打开 melonDS") {
                    onDismissDS(game)
                    onOpenStandaloneDS(game)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(coordinator.gameTransitionInProgress)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 455)
    }
}

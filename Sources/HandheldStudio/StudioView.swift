import AppKit
import ModernPlatforms
import ROMCatalog
import SwiftUI
import UniformTypeIdentifiers

enum StudioTheme {
    static let background = Color(red: 0.067, green: 0.074, blue: 0.086)
    static let panel = Color(red: 0.102, green: 0.113, blue: 0.128)
    static let line = Color.white.opacity(0.09)
    static let orange = Color(red: 1, green: 0.69, blue: 0.45)
    static let secondary = Color(red: 0.66, green: 0.68, blue: 0.72)
}

@MainActor
struct StudioView: View {
    @StateObject private var library: Library
    @ObservedObject var runtime: Runtime
    @AppStorage("azaharPath") private var azaharPath = ""
    @AppStorage("edenPath") private var edenPath = ""
    @AppStorage("ryubingPath") private var ryubingPath = ""
    @AppStorage("melonDSPath") private var melonDSPath = ""
    @StateObject private var azaharLink = LocalWirelessSession(console: .threeDS)
    @StateObject private var edenLink = LocalWirelessSession(console: .switchConsole)
    @StateObject private var ryubingLink = LocalWirelessSession(console: .switchRyubing)
    @StateObject private var dsInfrared = DSInfraredSession()
    @StateObject private var pocketWalker = PocketWalkerSession()
    @StateObject private var switchMotion = SwitchMotionSession()
    @State private var errorMessage: String?
    @State private var importing = false
    @State private var activeImports = 0
    @State private var preparingThreeDSApplication = false
    @State private var isDropTarget = false
    @State private var started = false
    @State private var importingSamples = false
    @State private var cartridgePatchGame: Game?
    @State private var cartridgePatchInfoGame: Game?
    @State private var slot2Game: Game?
    @State private var slot2SaveGame: Game?
    @State private var cableLinkGame: Game?
    @State private var eReaderLinkGame: Game?
    @State private var dsWirelessGame: Game?
    @State private var dsiGame: Game?
    @State private var dsInfraredGame: Game?
    @State private var dsDownloadPlayGame: Game?
    @State private var pocketWalkerGame: Game?
    @State private var showingDSSystem = false
    @State private var dsSystemNotice: String?
    @State private var showingSwitchSystem = false
    @State private var switchSystemEngine = ModernEngine.eden
    @State private var switchModsGame: Game?
    @State private var switchInspectionGame: Game?
    @State private var threeDSInspectionGame: Game?
    @State private var switchSaveGame: Game?
    @State private var switchUpdateGame: Game?
    @State private var switchDLCGame: Game?
    @State private var threeDSSaveGame: Game?
    @State private var threeDSUpdateGame: Game?
    @State private var threeDSTextureGame: Game?
    @State private var wirelessRequest: WirelessRequest?
    @State private var showingLocalRoom: LocalWirelessSession.Console?

    init(paths: StudioPaths, runtime: Runtime) {
        _library = StateObject(wrappedValue: Library(paths: paths))
        self.runtime = runtime
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 175, ideal: 198, max: 240)
        } detail: {
            Group {
                if let game = runtime.game {
                    HStack(spacing: 0) {
                        PlayerView(runtime: runtime, game: game, onClose: { attempt { try runtime.close() } })
                        if runtime.pocketWalkerAttached {
                            Divider()
                            PocketWalkerPanel(accessory: pocketWalker)
                        }
                    }
                } else {
                    libraryView
                }
            }
            .background(StudioTheme.background)
        }
        .navigationSplitViewStyle(.balanced)
        .tint(StudioTheme.orange)
        .alert("Handheld Studio", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .sheet(item: $cartridgePatchGame) { game in
            CartridgePatchSheet(game: game) { patch, expected in
                try await library.applyCartridgePatch(patch, to: game, verifying: expected)
            }
        }
        .sheet(item: $cartridgePatchInfoGame) { game in
            if let receipt = game.patchReceipt { CartridgePatchInfoSheet(title: game.title, receipt: receipt) }
        }
        .sheet(item: $slot2Game) { game in
            Slot2Sheet(game: game, gbaGames: library.games.filter { $0.platform == .gba }, dataPaths: library.paths) { rom, save, source in
                if let source {
                    try library.attachManagedSlot2(source: source, to: game)
                } else {
                    try library.attachSlot2(rom: rom, save: save, to: game)
                }
            }
        }
        .sheet(item: $slot2SaveGame) { game in
            if let host = library.games.first(where: { $0.id == game.id }) {
                Slot2SaveSheet(host: host, gbaGames: library.games.filter { $0.platform == .gba },
                               adopt: library.adoptSlot2Saves, select: library.selectSlot2Saves)
            }
        }
        .sheet(item: $cableLinkGame) { game in
            if let cable = game.platform.cable {
                CableLinkSheet(cable: cable, first: game, games: library.games.filter { $0.platform.cable == cable },
                               paths: library.paths, launch: { request in
                    let first = library.games.first(where: { $0.id == game.id }) ?? game
                    try runtime.open(first, link: request)
                    attempt { try library.markPlayed(first) }
                }, adopt: { first, second, sides in
                    var sizes: [CableSaveSide: Int] = [:]
                    for side in sides {
                        sizes[side] = try runtime.classicBatterySize(for: side == .player1 ? first : second)
                    }
                    try library.adoptCableSaves(first: first, second: second, sides: sides, expectedSizes: sizes)
                }, select: library.selectCableSaves)
            }
        }
        .sheet(item: $eReaderLinkGame) { game in
            EReaderLinkSheet(game: game, readers: library.games.filter { EReaderCartridge.canLink($0) }) { reader in
                try runtime.open(game, link: CableLinkRequest(opponent: reader, firstSave: nil, secondSave: nil, eReader: true))
                attempt { try library.markPlayed(game) }
            }
        }
        .sheet(item: $dsWirelessGame) { game in
            dsWirelessSheet(game)
        }
        .sheet(item: $dsiGame) { game in
            if let cartridge = DSiCartridge.inspect(game.url) {
                DSiModeSheet(game: game, profile: DSiGameProfile(game: game, paths: library.paths), cartridge: cartridge) { bootingGame in
                    if let reason = DSiCompanion.unavailableReason { throw StudioError(reason) }
                    try runtime.close()
                    let profile = try library.withDSiProfile(for: game) { $0 }
                    try await Task.detached(priority: .userInitiated) {
                        try profile.prepare(bootingGame: bootingGame)
                    }.value
                    try await DSiCompanion.launch(profile, bootingGame: bootingGame)
                    if bootingGame { try library.markPlayed(game) }
                } adopt: {
                    try runtime.close()
                    return try library.withDSiProfile(for: game) { try $0.adopt() }
                }
            }
        }
        .sheet(item: $dsInfraredGame) { game in
            DSInfraredSheet(first: game, games: library.games.filter { $0.platform == .ds },
                            paths: library.paths) { first, second, mode in
                try await launchDSLink(first, with: second, linkStart: mode)
            } adopt: { first, second, sides in
                guard !dsInfrared.active else { throw StudioError("请先退出两扇 DS 联机窗口。") }
                try runtime.close()
                try library.adoptDSLinkSaves(first: first, second: second, sides: sides)
            } selectSaves: { selection, first, second, adoption in
                guard !dsInfrared.active else { throw StudioError("请先退出两扇 DS 联机窗口。") }
                try runtime.close()
                try library.selectDSLinkSaves(selection, first: first, second: second, adoption: adoption)
            }
        }
        .sheet(item: $dsDownloadPlayGame) { game in
            let host = library.games.first { $0.id == game.id } ?? game
            DSDownloadPlaySheet(host: host, sources: library.games.filter { $0.platform == .ds && $0.id != host.id },
                                paths: library.paths) { source, fresh in
                try await launchDSLink(host, with: source, downloadPlay: true, startFresh: fresh)
            } adopt: { source in
                guard !dsInfrared.active else { throw StudioError("请先退出两扇下载游玩窗口。") }
                try runtime.close()
                try library.adoptDSDownloadPlaySaves(host: host, source: source)
            } selectSaves: { source, adoption, selection in
                guard !dsInfrared.active else { throw StudioError("请先退出两扇下载游玩窗口。") }
                try runtime.close()
                try library.setDSDownloadPlaySelection(selection, host: host, source: source, adoption: adoption)
            } migrationChain: { source, adoption in
                library.dsMigrationChain(host: host, source: source, adoption: adoption)
            } selectChain: { source, adoption, selection in
                guard !dsInfrared.active else { throw StudioError("请先退出两扇下载游玩窗口。") }
                try runtime.close()
                try library.setDSMigrationChainSelection(selection, host: host, source: source, adoption: adoption)
            }
        }
        .sheet(item: $pocketWalkerGame) { game in
            let images = PocketWalkerImages(directory: library.paths.gameDirectory(game).appending(path: "Pokéwalker", directoryHint: .isDirectory))
            PocketWalkerSetup(images: images) { try await launchWithPocketWalker(game, images: images) }
        }
        .sheet(isPresented: $showingDSSystem) {
            DSSystemSetupSheet(profile: library.paths.dsSystemProfile, notice: dsSystemNotice)
        }
        .sheet(isPresented: $showingSwitchSystem) {
            SwitchSystemSetupSheet(initialEngine: switchSystemEngine, override: engineOverride)
        }
        .sheet(item: $switchModsGame) { game in
            SwitchModsSheet(game: game, ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile,
                            override: engineOverride) { engine, title in
                try library.setSwitchModTitleID(title, engine: engine, for: game)
            }
        }
        .sheet(item: $switchInspectionGame) { game in
            SwitchFileInspectionSheet(game: game,
                                      application: ModernLauncher.installedApplication(for: game.switchEngine,
                                                                                      override: engineOverride(game.switchEngine)),
                                      ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile)
        }
        .sheet(item: $threeDSInspectionGame) { game in
            ThreeDSFileInspectionSheet(game: game)
        }
        .sheet(item: $switchSaveGame) { game in
            SwitchSaveSheet(game: game, libraryGames: library.games, paths: library.paths, engineOverride: engineOverride) { title in
                try library.setSwitchSaveTitleID(title, for: game)
            }
        }
        .sheet(item: $switchUpdateGame) { game in
            SwitchUpdatesSheet(game: game, paths: library.paths, application: engineOverride) { title, engine, choices in
                try library.setSwitchUpdates(title: title, engine: engine, choices: choices, for: game)
            }
        }
        .sheet(item: $switchDLCGame) { game in
            SwitchDLCSheet(game: game, paths: library.paths, application: engineOverride) { title, eden in
                try library.setSwitchDLC(title: title, eden: eden, for: game)
            }
        }
        .sheet(item: $threeDSSaveGame) { game in
            if let save = ThreeDSSave(game: game) {
                ThreeDSSaveSheet(game: game, games: library.games, save: save, paths: library.paths,
                                 application: engineOverride(.azahar)) {
                    runtime.game?.platform != .threeDS
                }
            }
        }
        .sheet(item: $threeDSUpdateGame) { game in
            if let titleID = game.threeDSBaseTitleID {
                ThreeDSUpdateSheet(game: game, titleID: titleID, paths: library.paths,
                                   application: engineOverride(.azahar)) {
                    runtime.game?.platform == .threeDS
                }
            }
        }
        .sheet(item: $threeDSTextureGame) { game in
            if let pack = ThreeDSTexturePack(for: game, paths: library.paths) {
                ThreeDSTexturePackSheet(game: game, pack: pack) { enabled in
                    try library.setThreeDSTexturePackEnabled(enabled, for: game)
                }
            }
        }
        .sheet(item: $wirelessRequest) { request in
            let game = request.game
            let console = request.console
            let session = wirelessSession(for: console)
            LocalWirelessSheet(session: session, first: game,
                               games: library.games.filter { wirelessConsole(for: $0) == wirelessConsole(for: game) }) { second, followsContent in
                if console == .threeDS, ModernLauncher.azaharUpdateInProgress {
                    throw ModernLaunchError.azaharUpdateInProgress
                }
                try runtime.close()
                let firstLaunch: (game: Game, program: URL)
                let secondLaunch: (game: Game, program: URL)
                if console == .threeDS {
                    firstLaunch = try await library.prepareThreeDSWirelessProgram(game)
                    secondLaunch = game.id == second.id ? firstLaunch : try await library.prepareThreeDSWirelessProgram(second)
                } else {
                    firstLaunch = (game, game.url)
                    secondLaunch = (second, second.url)
                }
                let updates = followsContent && console == .threeDS ? try ThreeDSWirelessUpdates(
                    first: threeDSWirelessUpdateSource(for: firstLaunch.game),
                    second: threeDSWirelessUpdateSource(for: secondLaunch.game)
                ) : nil
                let edenContent = followsContent && console == .switchConsole
                    ? EdenWirelessContent(first: game.edenWirelessSelection, second: second.edenWirelessSelection)
                    : nil
                let ryubingContent = followsContent && console == .switchRyubing
                    ? RyubingWirelessContent(first: game.canFollowRyubingWirelessContent,
                                             second: second.canFollowRyubingWirelessContent)
                    : nil
                let pair = library.paths.wirelessLinkDirectory(game, with: second, console: console)
                try await session.start(firstLaunch.program, secondLaunch.program, profileRoot: pair,
                                        using: engineOverride(console.engine),
                                        threeDSUpdates: updates, edenContent: edenContent,
                                        ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile, ryubingContent: ryubingContent)
                attempt { try library.markPlayed(game) }
            }
        }
        .sheet(item: $showingLocalRoom) { console in
            let session = wirelessSession(for: console)
            LocalRoomView(console: console, connection: session.connection, end: session.close)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            azaharLink.close()
            edenLink.close()
            ryubingLink.close()
            dsInfrared.close(terminating: true)
            pocketWalker.close(terminating: true)
            switchMotion.close()
        }
        .onChange(of: runtime.pocketWalkerAttached) { _, attached in
            if !attached { pocketWalker.close() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .studioImport)) { _ in chooseImportFiles() }
        .onReceive(NotificationCenter.default.publisher(for: .studioImportSamples)) { _ in importSamples() }
        .onChange(of: runtime.recordingError) { _, message in
            if let message { errorMessage = message }
        }
        .onOpenURL { url in
            Task { await importGames([url], replaceCurrentGame: true) }
        }
        .task {
            guard !started else { return }
            started = true
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(where: { $0 == "--ds-link" || $0 == "--ds-download-play" }),
               arguments.indices.contains(index + 2) {
                do {
                    guard let first = try library.insert([URL(fileURLWithPath: arguments[index + 1])]),
                          let second = try library.insert([URL(fileURLWithPath: arguments[index + 2])]) else { return }
                    try await launchDSLink(first, with: second, downloadPlay: arguments[index] == "--ds-download-play")
                } catch { errorMessage = error.localizedDescription }
            } else if let index = arguments.firstIndex(of: "--open-rom"), arguments.indices.contains(index + 1) {
                let url = URL(fileURLWithPath: arguments[index + 1])
                let motion: EdenMotionSettings.Controller? = if arguments.contains("--poke-ball-plus") {
                    .pokeBallPlus
                } else if arguments.contains("--switch-motion") {
                    arguments.contains("--handheld") ? .handheld : .joyConRight
                } else { nil }
                await importGames([url], replaceCurrentGame: true, motionController: motion)
            }
        }
    }

    private var sidebar: some View {
        List {
            Section {
                sidebarButton(nil, title: "全部游戏", icon: "square.grid.2x2")
            } header: {
                HStack(spacing: 8) {
                    Image(systemName: "gamecontroller.fill").foregroundStyle(StudioTheme.orange)
                    Text("HANDHELD STUDIO")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .tracking(0.4)
                }
                .padding(.vertical, 12)
                .accessibilityAddTraits(.isHeader)
            }
            Section("掌机") {
                ForEach(Platform.allCases) { platform in
                    sidebarButton(platform, title: platform.name, icon: platform.icon)
                }
            }
            Section("模拟器设置") {
                ForEach(ModernEngine.allCases, id: \.rawValue) { engine in
                    Button {
                        chooseEngine(engine)
                    } label: {
                        Label(engine.name, systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .help("选择 \(engine.name) 的 .app")
                }
                Button {
                    dsSystemNotice = nil
                    showingDSSystem = true
                } label: { Label("DS 系统资料", systemImage: "cpu") }
                .buttonStyle(.plain)
                Button {
                    switchSystemEngine = library.selection?.platform == .switchConsole
                        ? library.selection?.switchEngine ?? .eden : .eden
                    showingSwitchSystem = true
                } label: { Label("Switch 系统资料", systemImage: "cpu") }
                .buttonStyle(.plain)
                Button {
                    attempt {
                        let system = library.paths.system
                        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
                        guard NSWorkspace.shared.open(system) else { throw StudioError("无法打开系统资料目录。") }
                    }
                } label: {
                    Label("系统资料目录", systemImage: "folder")
                }
                .buttonStyle(.plain)
                if dsInfrared.active {
                    Button { dsInfrared.close() } label: {
                        Label("结束 DS 联机", systemImage: "wave.3.right.circle")
                    }
                    .buttonStyle(.plain)
                }
                if switchMotion.isActive {
                    Button { switchMotion.showPanel() } label: {
                        Label("Switch 体感控制", systemImage: "gyroscope")
                    }
                    .buttonStyle(.plain)
                }
                ForEach([azaharLink.console, edenLink.console, ryubingLink.console].filter {
                    wirelessSession(for: $0).connection != nil
                }) { console in
                    Button {
                        showingLocalRoom = console
                    } label: {
                        Label("\(console.name) 联机房间", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem {
                Button(action: chooseImportFiles) { Label("导入游戏", systemImage: "plus") }
                    .help("导入游戏 (⌘O)")
            }
        }
    }

    private func sidebarButton(_ platform: Platform?, title: String, icon: String) -> some View {
        let selected = library.platform == platform && runtime.game == nil
        return Button {
            attempt {
                try runtime.close()
                library.choose(platform)
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .frame(width: 15)
                    .foregroundStyle(selected ? StudioTheme.orange : StudioTheme.secondary)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let platform {
                    let count = library.games.filter { $0.platform == platform }.count
                    if count > 0 {
                        Text(count, format: .number).monospacedDigit().foregroundStyle(StudioTheme.secondary)
                            .font(.caption)
                    }
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? StudioTheme.orange.opacity(0.09) : Color.clear)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var libraryView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(library.platform?.name ?? "游戏库")
                        .font(.system(size: 34, weight: .semibold))
                    if !library.games.isEmpty {
                        Text("\(library.filtered.count) 个游戏")
                            .font(.subheadline).foregroundStyle(StudioTheme.secondary)
                    }
                }
                Spacer()
                if activeImports > 0 || preparingThreeDSApplication {
                    ProgressView(preparingThreeDSApplication ? "正在安装 3DS 游戏…" : "正在导入")
                        .controlSize(.small)
                }
                if !library.games.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(StudioTheme.secondary)
                        TextField("搜索游戏", text: $library.search).textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(width: 175)
                    .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(StudioTheme.line) }
                }
                Button(action: chooseImportFiles) {
                    Label("导入游戏", systemImage: "plus")
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(StudioTheme.orange)
                .foregroundStyle(StudioTheme.background)
                .controlSize(.large)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 23)
            Divider().overlay(StudioTheme.line)

            if library.filtered.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 270), spacing: 15)], spacing: 15) {
                        ForEach(library.filtered) { game in
                            card(game)
                        }
                    }
                    .padding(24)
                }
                if let game = library.selection,
                   game.platform == .switchConsole || game.platform == .threeDS ||
                    game.platform == .gb || game.platform == .gbc || canDownloadPlay(game) ||
                    (game.platform == .ds && (supportsDSHighResolution || DSiCartridge.inspect(game.url) != nil)),
                   library.filtered.contains(where: { $0.id == game.id }) {
                    HStack {
                        Text(game.title).lineLimit(1)
                            .foregroundStyle(StudioTheme.secondary)
                        Spacer()
                        if game.platform == .gb || game.platform == .gbc {
                            gameBoyModelPicker(game).fixedSize()
                                .help("下次单人启动时生效。")
                        } else if game.platform == .ds {
                            if DSiCartridge.inspect(game.url) != nil {
                                Button("DSi 模式…") { dsiGame = game }
                            }
                            if supportsDSHighResolution {
                                dsResolutionPicker(game).fixedSize()
                                    .help("下次启动生效。用于提高 3D 图形的内部渲染分辨率。")
                            }
                            if canDownloadPlay(game) {
                                Button("DS 下载游玩…") { dsDownloadPlayGame = game }
                                    .disabled(dsInfrared.active)
                            }
                        } else if game.platform == .threeDS {
                            if canSelectThreeDSResolution(game) {
                                threeDSResolutionPicker(game)
                                    .fixedSize()
                                    .help("提高内置 Azahar 的 3D 渲染分辨率，下次启动生效。")
                                if ThreeDSTexturePack(for: game, paths: library.paths) != nil {
                                    Button("材质包…") { threeDSTextureGame = game }
                                }
                            }
                            Picker("启动方式", selection: Binding(
                                get: { game.threeDSLaunchMode },
                                set: { mode in attempt { try library.setThreeDSLaunchMode(mode, for: game) } }
                            )) {
                                ForEach(ThreeDSLaunchMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                        .disabled(mode == .compatibility && AzaharCompatibility.application() == nil)
                                }
                            }
                            .fixedSize()
                            .help("兼容版有独立的设置和存档。")
                        } else {
                            Picker("启动内核", selection: Binding(
                                get: { game.switchEngine },
                                set: { engine in attempt { try library.setSwitchEngine(engine, for: game) } }
                            )) {
                                ForEach(ModernEngine.switchEngines, id: \.rawValue) { engine in
                                    Text(engine.name).tag(engine)
                                }
                            }
                            .fixedSize()
                            switchRenderScalePicker(game)
                                .fixedSize()
                                .help("下次从游戏库单人启动时生效。")
                            if game.switchEngine == .eden,
                               ModernLauncher.edenGraphicsApplication() != nil || game.preferredEdenGraphicsFix == true {
                                edenApplicationMenu(game)
                                .fixedSize()
                            } else {
                                Button("选择应用…") { chooseEngine(game.switchEngine) }
                            }
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(StudioTheme.panel)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            Task { await importGames(urls) }
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(StudioTheme.orange, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "gamecontroller")
                .font(.system(size: 39, weight: .light))
                .foregroundStyle(StudioTheme.orange)
                .padding(19)
                .background(StudioTheme.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 20))
            if !library.search.isEmpty {
                Text("找不到匹配的游戏").font(.title2.weight(.semibold))
                Button("清除搜索") { library.search = "" }.buttonStyle(.link)
            } else {
                Text("拖入游戏文件开始游玩").font(.title2.weight(.semibold))
                Text("导入单个游戏后会自动启动。批量导入后，点击游戏卡片游玩。")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(StudioTheme.secondary)
                    .font(.callout)
                Text("GB、GBC、GBA、DS、3DS、Switch · 支持 ZIP")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(StudioTheme.secondary)
                    .font(.caption)
                HStack {
                    Button("选择文件…", action: chooseImportFiles)
                        .buttonStyle(.borderedProminent)
                        .tint(StudioTheme.orange)
                        .foregroundStyle(StudioTheme.background)
                        .help("也可以按 ⌘O 导入游戏")
                    Button("导入测试游戏") { importSamples() }
                        .disabled(importingSamples)
                        .help("把随包的试玩样本加入游戏库")
                }
                if library.games.isEmpty {
                    Text("内置播放器可用方向键移动，X / Z 对应 A / B，Return 开始。")
                        .font(.caption)
                        .foregroundStyle(StudioTheme.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chooseImportFiles() {
        guard !importing else { return }
        importing = true
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let finish: (NSApplication.ModalResponse) -> Void = { result in
            importing = false
            guard result == .OK else { return }
            let files = panel.urls
            Task { await importGames(files) }
        }
        if let window = NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    private func importGames(_ urls: [URL], replaceCurrentGame: Bool = false,
                             motionController: EdenMotionSettings.Controller? = nil) async {
        activeImports += 1
        defer { activeImports -= 1 }
        do {
            let games = try await library.importFiles(urls)
            guard replaceCurrentGame || runtime.game == nil,
                  let game = games.first, games.allSatisfy({ $0.id == game.id }) else { return }
            if let motionController, game.platform == .switchConsole {
                launchExternal(game, on: .eden, motionMode: .controller(motionController))
            } else {
                launch(game)
            }
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func importSamples() {
        guard !importingSamples, let folder = Library.bundledSampleDirectory else { return }
        importingSamples = true
        Task { @MainActor in
            defer { importingSamples = false }
            let files = await Task.detached {
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
            }.value
            attempt {
                guard !files.isEmpty else { throw StudioError("当前构建没有附带测试游戏。") }
                try library.insertBundledSamples(files.sorted { $0.lastPathComponent < $1.lastPathComponent })
            }
        }
    }

    private func card(_ game: Game) -> some View {
        let selected = library.selected == game.id
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                library.selected = game.id
                launch(game)
            } label: {
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(LinearGradient(colors: [color(game.platform).opacity(0.25), StudioTheme.panel],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: game.platform.icon)
                        .font(.system(size: 40, weight: .ultraLight))
                        .foregroundStyle(color(game.platform).opacity(0.85))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(game.platform.shortName)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color(game.platform))
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 5))
                        .padding(10)
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.32), in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(9)
                }
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("启动 \(game.title)")
            Text(game.title).font(.headline).lineLimit(1)
            Text(game.lastPlayed.map { "上次启动 \($0.formatted(.relative(presentation: .named)))" } ?? game.platform.name)
                .font(.caption).foregroundStyle(StudioTheme.secondary).lineLimit(1)
            if let cartridge = game.slot2 {
                Label(cartridge.rom.deletingPathExtension().lastPathComponent, systemImage: "rectangle.inset.filled")
                    .font(.caption).foregroundStyle(StudioTheme.orange).lineLimit(1)
                    .help("已插入 GBA 卡带")
            }
        }
        .padding(10)
        .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(selected ? StudioTheme.orange.opacity(0.58) : StudioTheme.line) }
        .overlay(alignment: .topTrailing) {
            if game.platform == .ds {
                Group {
                    if game.slot2 == nil && game.slot2SaveAdoptions?.isEmpty != false {
                        Button { slot2Game = game } label: { cartridgeIcon(inserted: false) }
                            .buttonStyle(.plain)
                    } else {
                        Menu { slot2Actions(game) } label: { cartridgeIcon(inserted: game.slot2 != nil) }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                    }
                }
                .fixedSize()
                .padding(15)
                .accessibilityLabel("GBA 卡槽")
            }
        }
        .contextMenu {
            Button("启动游戏") { launch(game) }
            if game.platform == .switchConsole {
                switchRenderScalePicker(game)
                Menu("使用 Eden 体感游玩") {
                    ForEach(SwitchMotionMode.choices, id: \.self) { mode in
                        Button(mode.title) { launchExternal(game, on: .eden, motionMode: mode) }
                    }
                }
                if game.switchEngine == .eden { edenMotionPicker(game) }
                if game.switchEngine == .eden || game.preferredEdenGraphicsFix == true,
                   ModernLauncher.edenGraphicsApplication() != nil || game.preferredEdenGraphicsFix == true {
                    edenApplicationMenu(game)
                }
                if ["nca", "nsp", "xci"].contains(game.url.pathExtension.lowercased()) {
                    Button("检查 Switch 游戏文件…") { switchInspectionGame = game }
                }
                if ["nsp", "xci"].contains(game.url.pathExtension.lowercased()) {
                    Button("管理 Switch 游戏更新…") { switchUpdateGame = game }
                    Button("管理 Switch DLC…") { switchDLCGame = game }
                }
                if ["nca", "nsp", "xci"].contains(game.url.pathExtension.lowercased()) {
                    Button("迁移 Switch 游戏内存档…") { switchSaveGame = game }
                }
                Button("管理 Switch 模组…") { switchModsGame = game }
                Button("检查 Switch 系统资料…") {
                    switchSystemEngine = game.switchEngine
                    showingSwitchSystem = true
                }
                Menu("此游戏的启动内核") {
                    ForEach(ModernEngine.switchEngines, id: \.rawValue) { engine in
                        Button {
                            library.selected = game.id
                            attempt { try library.setSwitchEngine(engine, for: game) }
                        } label: {
                            if engine == game.switchEngine { Label(engine.name, systemImage: "checkmark") }
                            else { Text(engine.name) }
                        }
                    }
                }
            }
            if game.platform == .threeDS {
                Button("检查 3DS 游戏文件…") { threeDSInspectionGame = game }
                if !ThreeDSFile.requiresInstallation(game.url) {
                    Button("在 Azahar 中启动") { launch(game, forceExternal: true) }
                }
                if ThreeDSFile.supportsRepresentationSwitch(game.url) {
                    Button("切换压缩或原始备份…") { switchThreeDSRepresentation(for: game) }
                }
                if canSelectThreeDSResolution(game) { threeDSResolutionPicker(game) }
                if canSelectThreeDSResolution(game), ThreeDSTexturePack(for: game, paths: library.paths) != nil {
                    Button("管理 3DS 材质包…") { threeDSTextureGame = game }
                }
                if AzaharVulkanResolution.isAvailable(for: game.url) {
                    Menu("用 Azahar Vulkan 启动") {
                        ForEach(AzaharVulkanResolution.allCases, id: \.rawValue) { resolution in
                            Button(resolution.title) {
                                launchExternal(game, on: .azahar, useCompatibility: game.threeDSLaunchMode == .compatibility,
                                               azaharResolution: resolution)
                            }
                        }
                    }
                }
                if game.threeDSBaseTitleID != nil {
                    Button("管理 3DS 游戏更新…") { threeDSUpdateGame = game }
                }
                if ThreeDSSave(game: game) != nil {
                    Button("迁移 3DS 游戏内存档…") { threeDSSaveGame = game }
                }
                if !ThreeDSFile.requiresInstallation(game.url) {
                    Menu("此游戏的启动方式") {
                        ForEach(ThreeDSLaunchMode.allCases) { mode in
                            Button {
                                library.selected = game.id
                                attempt { try library.setThreeDSLaunchMode(mode, for: game) }
                            } label: {
                                if game.threeDSLaunchMode == mode { Label(mode.title, systemImage: "checkmark") }
                                else { Text(mode.title) }
                            }
                            .disabled(mode == .compatibility && AzaharCompatibility.application() == nil)
                        }
                    }
                }
            }
            if let console = wirelessConsole(for: game), LocalWirelessSession.isAvailable(on: console) {
                Button("\(console.name) 本地无线联机…") { wirelessRequest = WirelessRequest(game: game, console: console) }
            }
            if game.platform == .switchConsole,
               LocalWirelessSession.isAvailable(on: .switchRyubing, using: engineOverride(.ryubing)) {
                Button("Ryubing 本地无线联机…") { wirelessRequest = WirelessRequest(game: game, console: .switchRyubing) }
            }
            if game.platform == .ds {
                if DSiCartridge.inspect(game.url) != nil {
                    Button("DSi 模式…") { dsiGame = game }
                }
                if supportsDSHighResolution { dsResolutionPicker(game) }
                if (try? runtime.paths.core(ROMPlatform.dsClockCore)) != nil {
                    dsClockPicker(game)
                }
                Picker("DS 系统语言（下次启动）", selection: Binding(
                    get: { game.dsFirmwareLanguage },
                    set: { language in attempt { try library.setDSFirmwareLanguage(language, for: game) } }
                )) {
                    ForEach(DSFirmwareLanguage.allCases) { Text($0.title).tag($0) }
                }
                Toggle("用解释器启动（关闭 JIT）", isOn: Binding(
                    get: { game.preferredDSInterpreter == true },
                    set: { enabled in attempt { try library.setDSInterpreter(enabled, for: game) } }
                ))
                Button("DS 本地无线联机…") { dsWirelessGame = game }
                if (try? runtime.paths.core(DSInfraredSession.coreName)) != nil {
                    Button("DS 卡带红外联机…") { dsInfraredGame = game }
                        .disabled(dsInfrared.active)
                    if canDownloadPlay(game) {
                        Button("DS 下载游玩…") { dsDownloadPlayGame = game }
                            .disabled(dsInfrared.active)
                    }
                    if PocketWalkerSession.helper != nil, PocketWalkerSession.supports(game) {
                        Button("连接 Pokéwalker…") { pocketWalkerGame = game }
                            .disabled(pocketWalker.running)
                    }
                }
                slot2Actions(game)
            }
            if game.platform == .gb || game.platform == .gbc {
                gameBoyModelPicker(game)
            }
            if let cable = game.platform.cable, (try? runtime.paths.core(cable.coreName)) != nil {
                Button("\(cable.title)…") { cableLinkGame = game }
                if cable == .gameBoyAdvance, !EReaderCartridge.isReader(game) {
                    Button("连接 e-Reader…") { eReaderLinkGame = game }
                }
                if cable == .gameBoy {
                    Button("连接 Game Boy 打印机并启动") { launch(game, printer: true) }
                }
            }
            if game.platform.supportsCartridgePatches {
                Button("应用卡带补丁…") { cartridgePatchGame = game }
            }
            if game.patchReceipt != nil {
                Button("查看补丁信息…") { cartridgePatchInfoGame = game }
            }
            Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([game.url]) }
            Button("从游戏库移除", role: .destructive) { attempt { try library.remove(game) } }
        }
    }

    private func launchDSLink(_ game: Game, with second: Game, downloadPlay: Bool = false, startFresh: Bool = false,
                              linkStart: DSLinkSaveProfiles.Start = .resume) async throws {
        try runtime.close()
        try await dsInfrared.start(game, second, paths: library.paths, downloadPlay: downloadPlay,
                                   startFresh: startFresh, linkStart: linkStart) {
            try library.validateDSLinkSoloSelection(first: game, second: second)
        }
        attempt { try library.markPlayed(game) }
    }

    private func canDownloadPlay(_ game: Game) -> Bool {
        game.platform == .ds && library.games.contains { $0.platform == .ds && $0.id != game.id } &&
            (try? runtime.paths.core(DSInfraredSession.coreName)) != nil
    }

    private var supportsDSHighResolution: Bool { (try? runtime.paths.core(DSResolution.coreName)) != nil }

    private func gameBoyModelPicker(_ game: Game) -> some View {
        Picker("Game Boy 主机模式", selection: Binding(
            get: { game.gameBoyModel },
            set: { model in attempt { try library.setGameBoyModel(model, for: game) } }
        )) {
            ForEach(GameBoyModel.available(for: game)) { Text($0.title).tag($0) }
        }
    }

    private func dsResolutionPicker(_ game: Game) -> some View {
        Picker("3D 分辨率", selection: Binding(
            get: { game.dsResolution },
            set: { resolution in attempt { try library.setDSResolution(resolution, for: game) } }
        )) {
            ForEach(DSResolution.allCases) { Text($0.title).tag($0) }
        }
    }

    private func dsClockPicker(_ game: Game) -> some View {
        Picker("DS 时钟（下次启动）", selection: Binding(
            get: { game.dsClock },
            set: { mode in attempt { try library.setDSClock(mode, for: game) } }
        )) {
            ForEach(DSClockMode.allCases) { Text($0.title).tag($0) }
        }
    }

    private func launchWithPocketWalker(_ game: Game, images: PocketWalkerImages) async throws {
        var cartridge = game
        cartridge.slot2 = nil
        try runtime.close()
        let connection = try await pocketWalker.start(images: images)
        do { try runtime.open(cartridge, pocketWalker: connection) }
        catch { pocketWalker.close(); throw error }
        attempt { try library.markPlayed(game) }
    }

    private func dsWirelessSheet(_ game: Game) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("DS 本地无线联机").font(.title2.weight(.semibold))
            Text("在 melonDS 中选择 System → Multiplayer → Launch new instance，再在第二个窗口打开另一份 DS 游戏。")
            Text("两个窗口的按键可以在 Config → Input and hotkeys 设置。melonDS 使用自己的游戏内存档。")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dsWirelessGame = nil }.keyboardShortcut(.cancelAction)
                Button("打开 melonDS") {
                    dsWirelessGame = nil
                    launchExternal(game, on: .melonDS)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 455)
    }

    private func cartridgeIcon(inserted: Bool) -> some View {
        Image(systemName: "rectangle.inset.filled")
            .foregroundStyle(inserted ? StudioTheme.orange : StudioTheme.secondary)
            .frame(width: 29, height: 27)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func slot2Actions(_ game: Game) -> some View {
        Button(game.slot2 == nil ? "插入 GBA 卡带…" : "更换 GBA 卡带…") { slot2Game = game }
        if game.slot2?.pair != nil || game.slot2SaveAdoptions?.isEmpty == false {
            Button("管理双卡迁移存档…") { slot2SaveGame = game }
        }
        if let cartridge = game.slot2 {
            if cartridge.hasSave {
                Button("导出 GBA 存档副本…") { exportSlot2(game, cartridge: cartridge) }
            }
            Button("弹出 GBA 卡带") { attempt { try library.ejectSlot2(from: game) } }
        }
    }

    private func color(_ platform: Platform) -> Color {
        switch platform {
        case .gb: return Color(red: 0.72, green: 0.83, blue: 0.53)
        case .gbc: return Color(red: 0.74, green: 0.66, blue: 0.93)
        case .gba: return StudioTheme.orange
        case .ds: return Color(red: 0.47, green: 0.77, blue: 0.91)
        case .threeDS: return Color(red: 0.91, green: 0.57, blue: 0.65)
        case .switchConsole: return Color(red: 0.97, green: 0.55, blue: 0.45)
        }
    }

    private func runsInternally(_ game: Game) -> Bool {
        guard let core = game.platform.core else { return false }
        if game.platform != .threeDS { return true }
        if let enhanced = game.platform.romPlatform.optionalCoreName,
           (try? runtime.paths.core(enhanced)) != nil { return true }
        return (try? runtime.paths.core(core)) != nil
    }

    private func switchThreeDSRepresentation(for game: Game) {
        let panel = NSOpenPanel()
        panel.title = "选择同一份游戏的压缩版或原始版"
        panel.directoryURL = game.url.deletingLastPathComponent()
        let compressed = ThreeDSFile.compressedExtensions
        let suffix = game.url.pathExtension.lowercased()
        let candidates = compressed.contains(suffix)
            ? ThreeDSFile.extensions.subtracting(compressed).subtracting(["cia", "bcxi", "bcci"])
            : compressed.subtracting(["zcia"])
        panel.allowedContentTypes = candidates.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let replacement = panel.url else { return }
        Task {
            do { try await library.switchThreeDSRepresentation(of: game, to: replacement) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func canSelectThreeDSResolution(_ game: Game) -> Bool {
        game.threeDSLaunchMode == .automatic && runsInternally(game) && runtime.paths.threeDSVulkanRenderer() != nil
    }

    private func threeDSResolutionPicker(_ game: Game) -> some View {
        Picker("内置 3D 分辨率", selection: Binding(
            get: { game.threeDSResolution },
            set: { resolution in attempt { try library.setThreeDSResolution(resolution, for: game) } }
        )) {
            Text("原始").tag(AzaharVulkanResolution.native)
            Text("Vulkan 2×").tag(AzaharVulkanResolution.double)
            Text("Vulkan 3×").tag(AzaharVulkanResolution.triple)
        }
    }

    private func wirelessConsole(for game: Game) -> LocalWirelessSession.Console? {
        switch game.platform {
        case .threeDS: .threeDS
        case .switchConsole: .switchConsole
        default: nil
        }
    }

    private func wirelessSession(for console: LocalWirelessSession.Console) -> LocalWirelessSession {
        switch console {
        case .threeDS: azaharLink
        case .switchConsole: edenLink
        case .switchRyubing: ryubingLink
        }
    }

    private struct WirelessRequest: Identifiable {
        let game: Game
        let console: LocalWirelessSession.Console
        var id: UUID { game.id }
    }

    private func threeDSWirelessUpdateSource(for game: Game) throws -> ThreeDSUpdateStore? {
        guard let titleID = game.threeDSBaseTitleID else { return nil }
        let card: URL
        switch game.threeDSLaunchMode {
        case .automatic where ThreeDSFile.requiresInstallation(game.url) || runsInternally(game):
            card = library.paths.azaharBuiltInSDCard(for: game)
        case .compatibility:
            card = try AzaharSDCard.compatibility(profile: library.paths.azaharCompatibilityProfile)
        case .automatic, .standalone:
            guard let application = ModernLauncher.installedApplication(for: .azahar, override: engineOverride(.azahar)) else {
                throw ModernLaunchError.emulatorNotFound(.azahar)
            }
            card = try AzaharSDCard.standalone(application: application)
        }
        return ThreeDSUpdateStore(sdCard: card, baseTitleID: titleID)
    }

    private func launch(_ game: Game, forceExternal: Bool = false, printer: Bool = false) {
        guard !preparingThreeDSApplication else { return }
        if game.platform == .threeDS, !forceExternal, runsInternally(game),
           ThreeDSFile.requiresInstallation(game.url) {
            preparingThreeDSApplication = true
            Task { @MainActor in
                defer { preparingThreeDSApplication = false }
                do {
                    let prepared = try await library.prepareThreeDSApplication(game)
                    try runtime.open(prepared)
                    try library.markPlayed(prepared)
                } catch { errorMessage = error.localizedDescription }
            }
            return
        }
        if game.platform == .threeDS, !forceExternal, game.threeDSLaunchMode == .compatibility {
            launchExternal(game, on: .azahar, useCompatibility: true)
            return
        }
        if game.platform == .threeDS, game.threeDSLaunchMode == .standalone {
            launchExternal(game, on: .azahar)
            return
        }
        if let modern = game.platform.modern, forceExternal || !runsInternally(game) {
            launchExternal(game, on: modern == .nintendoSwitch ? game.switchEngine : modern.defaultEngine)
        } else {
            attempt {
                try runtime.open(game, printer: printer)
                try library.markPlayed(game)
            }
        }
    }

    private func launchExternal(_ game: Game, on engine: ModernEngine, useCompatibility: Bool = false,
                                azaharResolution: AzaharVulkanResolution? = nil,
                                motionMode: SwitchMotionMode? = nil,
                                applicationOverride: URL? = nil) {
        Task { @MainActor in
            do {
                let application: URL?
                if engine == .eden, applicationOverride == nil, game.preferredEdenGraphicsFix == true {
                    application = try preferredEdenGraphicsApplication()
                } else {
                    application = applicationOverride ?? engineOverride(engine)
                }
                if engine == .ryubing,
                   let installed = ModernLauncher.installedApplication(for: engine, override: application),
                   let profile = SwitchSystemProfile(engine: engine, application: installed, game: game.url,
                                                     ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile) {
                    let archive = game.url
                    try await Task.detached { try RyubingUpdateStore.checkSelectedUpdate(for: archive, profile: profile) }.value
                }
                try runtime.close()
                let compatibility = useCompatibility ? library.paths.azaharCompatibilityProfile : nil
                func start(_ motion: EdenMotionSettings?) async throws {
                    try await ModernLauncher.launch(game.url, on: engine, using: application,
                                                    ryubingHomebrewProfile: library.paths.ryubingHomebrewProfile,
                                                    azaharCompatibilityProfile: compatibility,
                                                    azaharVulkanResolution: azaharResolution,
                                                    edenGameUpdate: game.switchEdenUpdates?.startup,
                                                    edenGameDLC: game.switchEdenDLC?.startup, edenMotion: motion,
                                                    switchRenderScale: game.switchRenderScale(for: engine),
                                                    switchTitleIDHint: game.switchModTitleIDs?[engine.rawValue] ??
                                                        game.switchUpdateTitleID ?? game.switchDLCTitleID ?? game.switchSaveTitleID,
                                                    onSwitchFailure: { failure in
                                                        errorMessage = "「\(game.title)」已关闭。\n\(failure.localizedDescription)"
                                                    })
                }
                if engine == .eden, let mode = motionMode ?? game.edenMotionMode {
                    try await switchMotion.start(mode: mode) { try await start($0) }
                } else {
                    try await start(nil)
                }
                try library.markPlayed(game)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func preferredEdenGraphicsApplication() throws -> URL {
        guard let repaired = ModernLauncher.edenGraphicsApplication() else {
            throw StudioError("当前 Mac 无法使用 Eden 图形修复版。请在这款游戏的「Eden 应用」菜单中关闭图形修复版选项。")
        }
        if let standard = ModernLauncher.installedApplication(for: .eden, override: engineOverride(.eden)),
           let standardProfile = SwitchSystemProfile(engine: .eden, application: standard),
           let repairedProfile = SwitchSystemProfile(engine: .eden, application: repaired) {
            func paths(_ profile: SwitchSystemProfile) -> [String] {
                [profile.directory, profile.keys, profile.firmware, profile.modRoot, profile.saveRoot,
                 profile.accountProfiles, profile.edenConfiguration].compactMap { $0?.resolvingSymlinksInPath().path }
            }
            guard paths(standardProfile) == paths(repairedProfile) else {
                throw StudioError("图形修复版与当前 Eden 使用不同的系统资料或存档目录。请在这款游戏的「Eden 应用」菜单中关闭图形修复版选项。")
            }
        }
        return repaired
    }

    private func edenApplicationMenu(_ game: Game) -> some View {
        let repaired = ModernLauncher.edenGraphicsApplication()
        return Menu("Eden 应用") {
            Toggle("为此游戏启用图形修复版", isOn: Binding(
                get: { game.preferredEdenGraphicsFix == true },
                set: { enabled in attempt { try library.setEdenGraphicsFix(enabled, for: game) } }
            ))
            .disabled(repaired == nil && game.preferredEdenGraphicsFix != true)
            if let repaired {
                Button("用图形修复版启动") { launchExternal(game, on: .eden, applicationOverride: repaired) }
            }
            Button("选择应用…") { chooseEngine(.eden) }
        }
    }

    private func switchRenderScalePicker(_ game: Game) -> some View {
        Picker("内部倍率", selection: Binding(
            get: { game.switchRenderScale(for: game.switchEngine) },
            set: { scale in attempt { try library.setSwitchRenderScale(scale, for: game, on: game.switchEngine) } }
        )) {
            Text("沿用模拟器").tag(nil as SwitchRenderScale?)
            ForEach(SwitchRenderScale.allCases, id: \.self) { scale in
                Text("\(scale.rawValue)×").tag(Optional(scale))
            }
        }
    }

    private func edenMotionPicker(_ game: Game) -> some View {
        Picker("Eden 启动体感", selection: Binding(
            get: { game.edenMotionMode },
            set: { mode in attempt { try library.setEdenMotionMode(mode, for: game) } }
        )) {
            Text("沿用模拟器").tag(nil as SwitchMotionMode?)
            ForEach(SwitchMotionMode.choices, id: \.self) { mode in
                Text(mode.title).tag(Optional(mode))
            }
        }
    }

    private func engineOverride(_ engine: ModernEngine) -> URL? {
        let path: String
        switch engine {
        case .melonDS: path = melonDSPath
        case .azahar: path = azaharPath
        case .eden: path = edenPath
        case .ryubing: path = ryubingPath
        }
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    private func exportSlot2(_ game: Game, cartridge: Slot2Cartridge) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(cartridge.rom.deletingPathExtension().lastPathComponent)-slot2.sav"
        if panel.runModal() == .OK, let output = panel.url {
            attempt {
                let copy = try Slot2PairedSaves.exportCartridgeSave(paths: library.paths, host: game, cartridge: cartridge)
                try copy.write(to: output, options: .atomic)
            }
        }
    }

    private func chooseEngine(_ engine: ModernEngine) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "选择 \(engine.name) 的 .app"
        if panel.runModal() == .OK, let url = panel.url {
            guard ModernLauncher.installedApplication(for: engine, override: url) != nil else {
                errorMessage = "这个应用无法作为 \(engine.name) 打开。"
                return
            }
            switch engine {
            case .melonDS: melonDSPath = url.path
            case .azahar: azaharPath = url.path
            case .eden: edenPath = url.path
            case .ryubing: ryubingPath = url.path
            }
        }
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action() }
        catch let error as DSBootIssue {
            dsSystemNotice = error.localizedDescription
            showingDSSystem = true
        }
        catch { errorMessage = error.localizedDescription }
    }
}

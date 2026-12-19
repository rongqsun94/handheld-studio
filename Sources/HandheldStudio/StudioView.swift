import AppKit
import ModernPlatforms
import ROMCatalog
import StudioCoreSupport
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
    @StateObject private var coordinator: StudioCoordinator
    @StateObject private var azaharLink = LocalWirelessSession(console: .threeDS)
    @StateObject private var edenLink = LocalWirelessSession(console: .switchConsole)
    @StateObject private var ryubingLink = LocalWirelessSession(console: .switchRyubing)
    @StateObject private var dsInfrared = DSInfraredSession()
    @StateObject private var pocketWalker = PocketWalkerSession()
    @State private var dsAccessories: DSAccessoryCores?
    @State private var errorMessage: String?
    @State private var importing = false
    @State private var isDropTarget = false
    @State private var started = false
    @State private var sheet: StudioSheet?

    init(paths: StudioPaths, runtime: Runtime) {
        _coordinator = StateObject(wrappedValue: StudioCoordinator(library: Library(paths: paths), runtime: runtime,
                                                                   switchMotion: SwitchMotionSession()))
    }

    private var library: Library { coordinator.library }
    private var runtime: Runtime { coordinator.runtime }
    private var switchMotion: SwitchMotionSession { coordinator.switchMotion }
    private var gameTransitionStatus: String? { coordinator.gameTransitionActivity.map(RuntimeAlerts.message(for:)) }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 175, ideal: 198, max: 240)
        } detail: {
            detailContent.background(StudioTheme.background)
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
        .sheet(item: $sheet, content: sheetContent)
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
            Task { await importGames([url], intent: .openDocument) }
        }
        .task {
            let paths = library.paths
            dsAccessories = await Task.detached(priority: .utility) { DSAccessoryCores(paths: paths) }.value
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
                    try await coordinator.launchDSLink(first, with: second, session: dsInfrared,
                                                       downloadPlay: arguments[index] == "--ds-download-play",
                                                       reportHistoryError: presentError)
                } catch { errorMessage = RuntimeAlerts.message(for: error) }
            } else if let index = arguments.firstIndex(of: "--open-rom"), arguments.indices.contains(index + 1) {
                let url = URL(fileURLWithPath: arguments[index + 1])
                let motion: EdenMotionSettings.Controller? = if arguments.contains("--poke-ball-plus") {
                    .pokeBallPlus
                } else if arguments.contains("--switch-motion") {
                    arguments.contains("--handheld") ? .handheld : .joyConRight
                } else { nil }
                await importGames([url], intent: .commandLine(motion: motion))
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if let game = runtime.game {
            HStack(spacing: 0) {
                PlayerView(runtime: runtime, game: game, onClose: { returnToLibrary() },
                           onImportFailureWithoutSession: presentError)
                if runtime.pocketWalkerAttached {
                    Divider()
                    PocketWalkerPanel(accessory: pocketWalker)
                }
            }
            .disabled(coordinator.gameTransitionInProgress)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let status = gameTransitionStatus {
                    ProgressView(status)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(StudioTheme.panel)
                }
            }
        } else {
            libraryView
        }
    }

    private func presentGameSheet(_ action: StudioSheet.GameAction, for game: Game) {
        sheet = .game(game, action: action)
    }

    private func dismissDSWirelessSheet(for game: Game) {
        guard sheet?.id == .game(game.id, .dsWireless) else { return }
        sheet = nil
    }

    @ViewBuilder
    private func sheetContent(_ destination: StudioSheet) -> some View {
        switch destination {
        case .game(let game, let action):
            StudioGameSheetView(game: game, action: action, coordinator: coordinator, dsInfrared: dsInfrared,
                                pocketWalker: pocketWalker, wirelessSession: wirelessSession(for:),
                                onOpenStandaloneDS: { launchExternal($0, on: .melonDS) },
                                onDismissDS: dismissDSWirelessSheet(for:), reportError: presentError)
        case .dsSystem(let issue):
            DSSystemSetupSheet(profile: library.paths.dsSystemProfile, notice: issue.map(RuntimeAlerts.message(for:)))
        case .switchSystem(let engine):
            SwitchSystemSetupSheet(initialEngine: engine, override: coordinator.engineOverride)
        case .localRoom(let console):
            let session = wirelessSession(for: console)
            LocalRoomView(console: console, connection: session.connection, end: session.close)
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
                    sheet = .dsSystem()
                } label: { Label("DS 系统资料", systemImage: "cpu") }
                .buttonStyle(.plain)
                Button {
                    let engine = library.selection?.platform == .switchConsole
                        ? library.selection?.switchEngine ?? .eden : .eden
                    sheet = .switchSystem(initialEngine: engine)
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
                        sheet = .localRoom(console)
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
            if coordinator.gameTransitionInProgress { library.choose(platform) }
            else { returnToLibrary { library.choose(platform) } }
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
                if let status = gameTransitionStatus ?? (coordinator.activeImports > 0 ? "正在导入" : nil) {
                    ProgressView(status)
                        .controlSize(.small)
                }
                if !library.games.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(StudioTheme.secondary)
                        TextField("搜索游戏", text: Binding(get: { library.search }, set: { library.search = $0 }))
                            .textFieldStyle(.plain)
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
                                Button("DSi 模式…") { presentGameSheet(.dsi, for: game) }
                            }
                            if supportsDSHighResolution {
                                dsResolutionPicker(game).fixedSize()
                                    .help("下次启动生效。用于提高 3D 图形的内部渲染分辨率。")
                            }
                            if canDownloadPlay(game) {
                                Button("DS 下载游玩…") { presentGameSheet(.dsDownloadPlay, for: game) }
                                    .disabled(dsInfrared.active)
                            }
                        } else if game.platform == .threeDS {
                            if canSelectThreeDSResolution(game) {
                                threeDSResolutionPicker(game)
                                    .fixedSize()
                                    .help("提高内置 Azahar 的 3D 渲染分辨率，下次启动生效。")
                                if ThreeDSTexturePack(for: game, paths: library.paths) != nil {
                                    Button("材质包…") { presentGameSheet(.threeDSTexture, for: game) }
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
                        .disabled(coordinator.importingSamples)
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

    private func importGames(_ urls: [URL], intent: StudioCoordinator.ImportIntent = .library) async {
        do {
            if let launch = try await coordinator.importGames(urls, intent: intent) { start(launch) }
        } catch {
            if !Task.isCancelled { errorMessage = RuntimeAlerts.message(for: error) }
        }
    }

    private func importSamples() {
        guard !coordinator.importingSamples, let folder = Library.bundledSampleDirectory else { return }
        Task { @MainActor in
            do { try await coordinator.importBundledSamples(in: folder) }
            catch { presentError(error) }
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
            .disabled(coordinator.gameTransitionInProgress)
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
                        Button { presentGameSheet(.slot2, for: game) } label: { cartridgeIcon(inserted: false) }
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
                .disabled(coordinator.gameTransitionInProgress)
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
                    Button("检查 Switch 游戏文件…") { presentGameSheet(.switchInspection, for: game) }
                }
                if ["nsp", "xci"].contains(game.url.pathExtension.lowercased()) {
                    Button("管理 Switch 游戏更新…") { presentGameSheet(.switchUpdate, for: game) }
                    Button("管理 Switch DLC…") { presentGameSheet(.switchDLC, for: game) }
                }
                if ["nca", "nsp", "xci"].contains(game.url.pathExtension.lowercased()) {
                    Button("迁移 Switch 游戏内存档…") { presentGameSheet(.switchSave, for: game) }
                }
                Button("管理 Switch 模组…") { presentGameSheet(.switchMods, for: game) }
                Button("检查 Switch 系统资料…") {
                    sheet = .switchSystem(initialEngine: game.switchEngine)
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
                Button("检查 3DS 游戏文件…") { presentGameSheet(.threeDSInspection, for: game) }
                if !ThreeDSFile.requiresInstallation(game.url) {
                    Button("在 Azahar 中启动") { launch(game, forceExternal: true) }
                }
                if ThreeDSFile.supportsRepresentationSwitch(game.url) {
                    Button("切换压缩或原始备份…") { switchThreeDSRepresentation(for: game) }
                }
                if canSelectThreeDSResolution(game) { threeDSResolutionPicker(game) }
                if canSelectThreeDSResolution(game), ThreeDSTexturePack(for: game, paths: library.paths) != nil {
                    Button("管理 3DS 材质包…") { presentGameSheet(.threeDSTexture, for: game) }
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
                    Button("管理 3DS 游戏更新…") { presentGameSheet(.threeDSUpdate, for: game) }
                }
                if ThreeDSSave(game: game) != nil {
                    Button("迁移 3DS 游戏内存档…") { presentGameSheet(.threeDSSave, for: game) }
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
                Button("\(console.name) 本地无线联机…") { presentGameSheet(.localWireless(console), for: game) }
            }
            if game.platform == .switchConsole,
               LocalWirelessSession.isAvailable(on: .switchRyubing, using: coordinator.engineOverride(.ryubing)) {
                Button("Ryubing 本地无线联机…") { presentGameSheet(.localWireless(.switchRyubing), for: game) }
            }
            if game.platform == .ds {
                if DSiCartridge.inspect(game.url) != nil {
                    Button("DSi 模式…") { presentGameSheet(.dsi, for: game) }
                }
                if supportsDSHighResolution { dsResolutionPicker(game) }
                if let core = try? runtime.paths.dsCore(resolution: .native),
                   core.lastPathComponent != ROMPlatform.nds.coreName {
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
                Button("DS 本地无线联机…") { presentGameSheet(.dsWireless, for: game) }
                if dsAccessories?[.link] != nil {
                    Button("DS 卡带红外联机…") { presentGameSheet(.dsInfrared, for: game) }
                        .disabled(dsInfrared.active)
                }
                if canDownloadPlay(game) {
                    Button("DS 下载游玩…") { presentGameSheet(.dsDownloadPlay, for: game) }
                        .disabled(dsInfrared.active)
                }
                if dsAccessories?[.pocketWalker] != nil, PocketWalkerSession.helper != nil, PocketWalkerSession.supports(game) {
                    Button("连接 Pokéwalker…") { presentGameSheet(.pocketWalker, for: game) }
                        .disabled(pocketWalker.running)
                }
                slot2Actions(game)
            }
            if game.platform == .gb || game.platform == .gbc {
                gameBoyModelPicker(game)
            }
            if let cable = game.platform.cable, (try? runtime.paths.core(cable.coreName)) != nil {
                Button("\(cable.title)…") { presentGameSheet(.cableLink, for: game) }
                if cable == .gameBoyAdvance, !EReaderCartridge.isReader(game) {
                    Button("连接 e-Reader…") { presentGameSheet(.eReaderLink, for: game) }
                }
                if cable == .gameBoy {
                    Button("连接 Game Boy 打印机并启动") { launch(game, printer: true) }
                }
            }
            if game.platform.supportsCartridgePatches {
                Button("应用卡带补丁…") { presentGameSheet(.cartridgePatch, for: game) }
            }
            if game.patchReceipt != nil {
                Button("查看补丁信息…") { presentGameSheet(.cartridgePatchInfo, for: game) }
            }
            Button("在 Finder 显示") { NSWorkspace.shared.activateFileViewerSelecting([game.url]) }
            Button("从游戏库移除", role: .destructive) { attempt { try library.remove(game) } }
        }
    }

    private func canDownloadPlay(_ game: Game) -> Bool {
        game.platform == .ds && library.games.contains { $0.platform == .ds && $0.id != game.id } &&
            dsAccessories?[.downloadPlay] != nil
    }

    private var supportsDSHighResolution: Bool { (try? runtime.paths.dsCore(resolution: .double)) != nil }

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

    private func cartridgeIcon(inserted: Bool) -> some View {
        Image(systemName: "rectangle.inset.filled")
            .foregroundStyle(inserted ? StudioTheme.orange : StudioTheme.secondary)
            .frame(width: 29, height: 27)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func slot2Actions(_ game: Game) -> some View {
        Button(game.slot2 == nil ? "插入 GBA 卡带…" : "更换 GBA 卡带…") { presentGameSheet(.slot2, for: game) }
        if game.slot2?.pair != nil || game.slot2SaveAdoptions?.isEmpty == false {
            Button("管理双卡迁移存档…") { presentGameSheet(.slot2Save, for: game) }
        }
        if let cartridge = game.slot2 {
            if cartridge.hasSave {
                Button("导出 GBA 存档副本…") { exportSlot2(game, cartridge: cartridge) }
            }
            Button("弹出 GBA 卡带") {
                performSlot2SaveOperation { try await coordinator.updateSlot2(.eject(host: game)) }
            }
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
        game.threeDSLaunchMode == .automatic && coordinator.runsInternally(game) && runtime.paths.threeDSVulkanRenderer() != nil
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

    private func launch(_ game: Game, forceExternal: Bool = false, printer: Bool = false) {
        guard !coordinator.gameTransitionInProgress else { return }
        start(coordinator.launchPlan(for: game, forceExternal: forceExternal, printer: printer))
    }

    private func start(_ launch: StudioCoordinator.Launch) {
        guard !coordinator.gameTransitionInProgress else { return }
        switch launch {
        case .builtIn(let game, let printer, let installing):
            launchBuiltIn(game, printer: printer, installing: installing)
        case .external(let request):
            launchExternal(request)
        }
    }

    private func launchBuiltIn(_ game: Game, printer: Bool, installing: Bool) {
        Task { @MainActor in
            guard !coordinator.gameTransitionInProgress else { return }
            do {
                try await coordinator.launchBuiltIn(game, printer: printer, installing: installing)
            } catch is CancellationError {
                return
            } catch {
                presentError(error)
            }
        }
    }

    private func returnToLibrary(then action: @escaping @MainActor () -> Void = {}) {
        Task { @MainActor in
            guard !coordinator.gameTransitionInProgress else { return }
            do {
                try await coordinator.closeGame()
                action()
            } catch is CancellationError {
                return
            } catch {
                presentError(error)
            }
        }
    }

    private func launchExternal(_ game: Game, on engine: ModernEngine, useCompatibility: Bool = false,
                                azaharResolution: AzaharVulkanResolution? = nil,
                                motionMode: SwitchMotionMode? = nil,
                                applicationOverride: URL? = nil) {
        launchExternal(.init(game: game, engine: engine, useCompatibility: useCompatibility,
                             azaharResolution: azaharResolution, motionMode: motionMode,
                             applicationOverride: applicationOverride))
    }

    private func launchExternal(_ request: StudioCoordinator.ExternalLaunch) {
        Task { @MainActor in
            guard !coordinator.gameTransitionInProgress else { return }
            do {
                try await coordinator.launchExternal(request) { failure in
                    errorMessage = RuntimeAlerts.externalGameClosed(request.game.title, failure: failure)
                }
            } catch is CancellationError {
                return
            } catch { errorMessage = RuntimeAlerts.message(for: error) }
        }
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

    private func exportSlot2(_ game: Game, cartridge: Slot2Cartridge) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(cartridge.rom.deletingPathExtension().lastPathComponent)-slot2.sav"
        if panel.runModal() == .OK, let output = panel.url {
            performSlot2SaveOperation {
                try await coordinator.exportSlot2Save(for: game, cartridge: cartridge, to: output)
            }
        }
    }

    private func performSlot2SaveOperation(_ operation: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            guard !coordinator.gameTransitionInProgress else { return }
            do { try await operation() }
            catch is CancellationError { return }
            catch { presentError(error) }
        }
    }

    private func chooseEngine(_ engine: ModernEngine) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "选择 \(engine.name) 的 .app"
        if panel.runModal() == .OK, let url = panel.url {
            attempt { try coordinator.selectEngineApplication(url, for: engine) }
        }
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action() }
        catch { presentError(error) }
    }

    private func presentError(_ error: Error) {
        if let issue = (error as? DSBootIssue) ?? (error as? DSNativeLaunchFailure)?.bootIssue {
            sheet = .dsSystem(issue: issue)
        } else {
            errorMessage = RuntimeAlerts.message(for: error)
        }
    }
}

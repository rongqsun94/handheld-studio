import AppKit
import ModernPlatforms
import SwiftUI

@MainActor
struct SwitchModsSheet: View {
    let game: Game
    let ryubingHomebrewProfile: URL
    let override: (ModernEngine) -> URL?
    let remember: (ModernEngine, String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var engine: ModernEngine
    @State private var titleID = ""
    @State private var automaticTitleID: String?
    @State private var savedIDs: [String: String]
    @State private var shelf: SwitchModShelf?
    @State private var mods: [SwitchModShelf.Mod] = []
    @State private var busy = false
    @State private var error: String?

    init(game: Game, ryubingHomebrewProfile: URL, override: @escaping (ModernEngine) -> URL?,
         remember: @escaping (ModernEngine, String) throws -> Void) {
        self.game = game
        self.ryubingHomebrewProfile = ryubingHomebrewProfile
        self.override = override
        self.remember = remember
        _engine = State(initialValue: game.switchEngine)
        _savedIDs = State(initialValue: game.switchModTitleIDs ?? [:])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("管理 Switch 模组").font(.title2.weight(.semibold))
                Text(game.title).foregroundStyle(StudioTheme.secondary)
            }
            HStack(spacing: 16) {
                Picker("模拟器", selection: $engine) {
                    ForEach(ModernEngine.switchEngines, id: \.self) { Text($0.name).tag($0) }
                }
                LabeledContent("Title ID") {
                    TextField("Title ID", text: $titleID, prompt: Text("16 位十六进制"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                }
            }
            .disabled(busy)

            if let shelf {
                Text(shelf.installedFolder.path).font(.caption.monospaced()).textSelection(.enabled)
                    .foregroundStyle(StudioTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if SwitchTitleID.normalize(titleID) == nil {
                Text("可在模拟器的游戏详情或模组目录中查看 Title ID。")
                    .foregroundStyle(StudioTheme.secondary)
            }

            ScrollView {
                if mods.isEmpty {
                    Text("暂无模组").foregroundStyle(StudioTheme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 155)
                } else {
                    VStack(spacing: 0) {
                        ForEach(mods) { mod in
                            HStack {
                                Image(systemName: "folder").foregroundStyle(StudioTheme.secondary)
                                Text(mod.name).lineLimit(1).help(mod.name)
                                Spacer()
                                Text(mod.installed ? "已安装" : "已停用").foregroundStyle(StudioTheme.secondary)
                                Button(mod.installed ? "停用" : "恢复") {
                                    update { try $0.setInstalled(!mod.installed, for: mod) }
                                }
                                .accessibilityLabel("\(mod.installed ? "停用" : "恢复") \(mod.name)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            Divider()
                        }
                    }
                }
            }
            .frame(height: 170)
            .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 7))
            .disabled(busy)

            Text("模组文件夹需含 romfs、exefs 或 cheats。重启游戏后重新加载。")
                .foregroundStyle(StudioTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("打开模组目录") {
                    do {
                        if let shelf { NSWorkspace.shared.open(try shelf.openableFolder()) }
                    } catch { self.error = RuntimeAlerts.message(for: error) }
                }
                .disabled(shelf == nil || busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("完成", action: finish).keyboardShortcut(.cancelAction).disabled(busy)
                Button("导入模组文件夹…", action: importFolder)
                    .buttonStyle(.borderedProminent)
                    .disabled(shelf == nil || busy)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 590)
        .interactiveDismissDisabled(busy)
        .onChange(of: SwitchTitleID.normalize(titleID)) { _, _ in refresh() }
        .task(id: engine) {
            loadTitleID()
            await detectTitleID()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !busy { refresh() }
        }
    }

    private func loadTitleID() {
        automaticTitleID = nil
        titleID = savedIDs[engine.rawValue].flatMap(SwitchTitleID.normalize) ?? ""
        refresh()
    }

    private func currentProfile(_ engine: ModernEngine) -> SwitchSystemProfile? {
        guard let application = ModernLauncher.installedApplication(for: engine, override: override(engine)) else { return nil }
        return SwitchSystemProfile(engine: engine, application: application, game: game.url,
                                   ryubingHomebrewProfile: ryubingHomebrewProfile)
    }

    private func detectTitleID() async {
        let selected = engine
        guard titleID.isEmpty, savedIDs[selected.rawValue].flatMap(SwitchTitleID.normalize) == nil else { return }
        let detected = await SwitchTitleID.detect(for: game, profile: currentProfile(selected), allowStandalone: true)
        guard !Task.isCancelled, engine == selected, titleID.isEmpty, let detected else { return }
        automaticTitleID = detected
        titleID = detected
        refresh()
    }

    private func refresh() {
        error = nil
        shelf = nil
        mods = []
        guard let title = SwitchTitleID.normalize(titleID) else { return }
        guard let profile = currentProfile(engine) else {
            error = RuntimeAlerts.chooseSwitchApplication(engine)
            return
        }
        do {
            let destination = try SwitchModShelf(modRoot: profile.modRoot, engine: engine, titleID: title)
            mods = try destination.mods()
            shelf = destination
        } catch { self.error = RuntimeAlerts.message(for: error) }
    }

    private func storeTitleID() throws {
        if let title = SwitchTitleID.normalize(titleID), savedIDs[engine.rawValue] != title {
            try remember(engine, title)
            savedIDs[engine.rawValue] = title
        }
    }

    private func finish() {
        do {
            if SwitchTitleID.normalize(titleID) != automaticTitleID { try storeTitleID() }
            dismiss()
        }
        catch { self.error = RuntimeAlerts.message(for: error) }
    }

    private func importFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择模组文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let source = panel.url {
            update { try $0.install(from: source) }
        }
    }

    private func update(_ action: @escaping @Sendable (SwitchModShelf) throws -> Void) {
        guard let shelf, !busy else { return }
        do { try storeTitleID() }
        catch {
            self.error = RuntimeAlerts.message(for: error)
            return
        }
        busy = true
        Task {
            defer { busy = false }
            let result = await Task.detached { Result { try action(shelf) } }.value
            refresh()
            if case .failure(let issue) = result { error = RuntimeAlerts.message(for: issue) }
        }
    }
}

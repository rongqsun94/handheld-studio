import AppKit
import ModernPlatforms
import ROMCatalog
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SwitchUpdatesSheet: View {
    let game: Game
    let paths: StudioPaths
    let application: (ModernEngine) -> URL?
    let remember: (String, ModernEngine, SwitchUpdateChoices) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var engine: ModernEngine
    @State private var titleID: String
    @State private var preservesTitle: Bool
    @State private var edenSaved: EdenUpdateChoices?
    @State private var current = SwitchUpdateChoices(selection: .emulator)
    @State private var saved = SwitchUpdateChoices(selection: .emulator)
    @State private var store: RyubingUpdateStore?
    @State private var supportedFile = false
    @State private var supportedProfile = false
    @State private var portable = false
    @State private var busy = false
    @State private var packageImport: Task<(archive: URL, identification: SwitchUpdateIdentification), Error>?
    @State private var message: String?
    @State private var hasError = false

    init(game: Game, paths: StudioPaths, application: @escaping (ModernEngine) -> URL?,
         remember: @escaping (String, ModernEngine, SwitchUpdateChoices) throws -> Void) {
        self.game = game
        self.paths = paths
        self.application = application
        self.remember = remember
        _engine = State(initialValue: game.switchEngine)
        let savedTitle = SwitchTitleID.normalize(game.switchUpdateTitleID ?? "")
            ?? game.switchEdenUpdates.map(\.titleID).flatMap(SwitchTitleID.normalize)
        _titleID = State(initialValue: savedTitle ?? "")
        _preservesTitle = State(initialValue: savedTitle != nil)
        _edenSaved = State(initialValue: game.switchEdenUpdates)
    }

    private var normalizedID: String? { SwitchTitleID.normalize(titleID) }
    private var titleInput: Binding<String> {
        Binding(get: { titleID }, set: { value in
            guard titleID != value else { return }
            preservesTitle = true
            titleID = value
        })
    }
    private var dirty: Bool { current != saved }
    private var editable: Bool { supportedFile && supportedProfile && normalizedID != nil && !busy }
    private var fallback: SwitchUpdateChoices.Selection { engine == .eden ? .emulator : .base }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 3) {
                Text("管理 Switch 游戏更新").font(.title2.weight(.semibold))
                Text(game.title).foregroundStyle(StudioTheme.secondary)
            }
            HStack(spacing: 14) {
                Picker("模拟器", selection: $engine) {
                    ForEach(ModernEngine.switchEngines, id: \.self) { Text($0.name).tag($0) }
                }
                LabeledContent("Title ID") {
                    TextField("Title ID", text: titleInput, prompt: Text("本体的 16 位编号"))
                        .labelsHidden().font(.system(.body, design: .monospaced))
                        .accessibilityLabel("Title ID")
                }
            }
            .disabled(busy || dirty)

            if editable || busy && supportedFile && supportedProfile && normalizedID != nil {
                updateChoices
            } else if !supportedFile {
                Text("游戏更新适用于以标准 XCI 或含 NCA 的 NSP 启动的游戏。")
                    .foregroundStyle(StudioTheme.secondary)
            } else if portable {
                Text("便携版 Eden 的更新可在模拟器的 Add-Ons 中管理。")
                    .foregroundStyle(StudioTheme.secondary)
            } else if normalizedID == nil {
                Text("可在模拟器的游戏详情中查看本体 Title ID。")
                    .foregroundStyle(StudioTheme.secondary)
            }

            if let message {
                Text(message).foregroundStyle(hasError ? Color.red : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if portable { Button("打开 Eden", action: openEden).disabled(busy) }
                if editable { Button("添加更新包…", action: addPackage) }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let packageImport { Button("取消导入") { packageImport.cancel() } }
                if dirty { Button("撤销改动") { current = saved; message = nil }.disabled(busy) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("应用", action: save).buttonStyle(.borderedProminent)
                    .disabled(!editable || !dirty)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 605)
        .interactiveDismissDisabled(busy)
        .onDisappear { packageImport?.cancel() }
        .onChange(of: normalizedID) { _, _ in load() }
        .task(id: engine) {
            let selectedEngine = engine
            let url = game.url
            let container = await Task.detached(priority: .userInitiated) {
                SwitchContainerInspection.inspect(url)
            }.value
            guard !Task.isCancelled, engine == selectedEngine else { return }
            supportedFile = container?.issue == nil && (container?.contentArchiveCount ?? 0) > 0
            load()
            await fillTitleID()
        }
    }

    private var updateChoices: some View {
        VStack(alignment: .leading, spacing: 9) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if engine == .eden { row(.emulator, name: "跟随 Eden 配置") }
                    row(.base, name: engine == .eden ? "仅启动本体" : "清除更新选择")
                    ForEach(current.packages, id: \.self) { url in
                        row(.package(url), name: url.lastPathComponent, url: url)
                    }
                }
            }
            .frame(height: 170)
            .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 7))
            .disabled(busy)
            Text(engine == .eden
                 ? "重启游戏后使用所选更新包。选定文件时，Eden 仅从该包读取外部内容。"
                 : "退出 Ryubing 后应用设置。重启游戏后使用所选更新包。")
                .foregroundStyle(StudioTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ selection: SwitchUpdateChoices.Selection, name: String, url: URL? = nil) -> some View {
        HStack {
            Button {
                current.selection = selection
                message = nil
            } label: {
                Label(name, systemImage: current.selection == selection ? "largecircle.fill.circle" : "circle")
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help(url?.path ?? name)
            if let url {
                if !FileManager.default.isReadableFile(atPath: url.path) {
                    Text("文件不可读").foregroundStyle(StudioTheme.secondary)
                }
                Button {
                    current.remove(url, fallback: fallback)
                } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("移除 \(name) 的登记")
                .help("移除登记")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
    }

    private func systemProfile(for engine: ModernEngine) -> SwitchSystemProfile? {
        guard let app = ModernLauncher.installedApplication(for: engine, override: application(engine)) else { return nil }
        return SwitchSystemProfile(engine: engine, application: app, game: game.url)
    }

    private func fillTitleID() async {
        guard supportedFile, !preservesTitle, !busy, !dirty else { return }
        let originalTitle = titleID
        let selectedEngine = engine
        let detected: String?
        if let profile = systemProfile(for: selectedEngine) {
            detected = await SwitchTitleID.detect(for: game, profile: profile)
        } else {
            detected = nil
        }
        guard !Task.isCancelled, engine == selectedEngine, titleID == originalTitle,
              !preservesTitle, !busy, !dirty else { return }
        if let detected {
            titleID = detected
        } else if titleID.isEmpty {
            let modTitles = Set((game.switchModTitleIDs ?? [:]).values.compactMap(SwitchTitleID.normalize))
            let sharedModTitle = modTitles.count == 1 ? modTitles.first : nil
            titleID = [game.switchDLCTitleID, game.switchSaveTitleID, sharedModTitle]
                .compactMap { $0.flatMap(SwitchTitleID.normalize) }.first ?? ""
        }
    }

    private func load() {
        message = nil
        store = nil
        supportedProfile = false
        portable = false
        saved = SwitchUpdateChoices(selection: fallback)
        current = saved
        guard supportedFile, let id = normalizedID else { return }
        guard let profile = systemProfile(for: engine) else {
            hasError = true
            message = RuntimeAlerts.chooseSwitchApplication(engine)
            return
        }
        do {
            if engine == .eden {
                portable = profile.usesPortableEdenConfiguration
                guard !portable else { return }
                if let edenSaved, edenSaved.titleID == id { saved = edenSaved.choices }
            } else if let native = RyubingUpdateStore(profile: profile.directory, titleID: id) {
                saved = try native.load()
                store = native
            }
            current = saved
            supportedProfile = true
        } catch {
            hasError = true
            message = RuntimeAlerts.message(for: error)
        }
    }

    private func addPackage() {
        guard editable, let title = normalizedID, let id = UInt64(title, radix: 16),
              let profile = systemProfile(for: engine) else { return }
        let panel = NSOpenPanel()
        panel.title = "选择游戏更新包"
        panel.directoryURL = game.url.deletingLastPathComponent()
        panel.allowedContentTypes = SwitchAddOnImport.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let input = panel.url else { return }
        let base = game.url
        let paths = paths
        let keys = profile.keys
        busy = true
        message = nil
        let worker = Task.detached(priority: .userInitiated) {
            try SwitchAddOnImport.update(input, game: base, titleID: id, keys: keys, paths: paths)
        }
        packageImport = worker
        Task {
            defer {
                packageImport = nil
                busy = false
            }
            do {
                let result = try await worker.value
                if !current.packages.contains(result.archive) { current.packages.append(result.archive) }
                hasError = false
                message = Self.inspectionNotice(result.identification)
            } catch is CancellationError {
                hasError = false
                message = "已取消导入。"
            } catch {
                hasError = true
                message = RuntimeAlerts.message(for: error)
            }
        }
    }

    private func save() {
        guard let id = normalizedID, let number = UInt64(id, radix: 16), editable,
              let profile = systemProfile(for: engine) else { return }
        let choices = current
        let previous = saved
        let engine = engine
        let pathOverride = application(engine)
        let target = store
        let base = game.url
        busy = true
        Task {
            defer { busy = false }
            do {
                let result: SwitchUpdateIdentification? = try await Task.detached {
                    switch choices.selection {
                    case .package(let update):
                        return try SwitchUpdateValidation.check(update, game: base, titleID: number, keys: profile.keys)
                    case .base:
                        try SwitchUpdateValidation.checkBaseTitle(number, game: base, keys: profile.keys)
                    case .emulator: break
                    }
                    return nil
                }.value
                try remember(id, engine, choices)
                if let target {
                    try await ModernLauncher.withRyubingClosed(using: pathOverride) {
                        try target.save(choices, previous: previous)
                    }
                } else {
                    edenSaved = EdenUpdateChoices(titleID: id, choices: choices)
                }
                saved = choices
                preservesTitle = true
                hasError = false
                message = result.flatMap(Self.inspectionNotice).map { "已保存。\($0)" } ?? "已保存。下次启动游戏时生效。"
            } catch {
                hasError = true
                message = RuntimeAlerts.message(for: error)
            }
        }
    }

    private static func inspectionNotice(_ result: SwitchUpdateIdentification) -> String? {
        switch result {
        case .missingHeaderKey, .unreadable: "暂时无法核对更新包编号，模拟器会在启动时检查。"
        case .mixedTitles: "更新包还含有其他游戏的内容，模拟器会在启动时选择对应的更新。"
        default: nil
        }
    }

    private func openEden() {
        busy = true
        Task {
            defer { busy = false }
            do { try await ModernLauncher.openSwitchSettings(for: .eden, using: application(.eden)) }
            catch { hasError = true; message = RuntimeAlerts.message(for: error) }
        }
    }
}

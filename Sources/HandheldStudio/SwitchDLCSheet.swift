import AppKit
import ModernPlatforms
import ROMCatalog
import SwiftUI
import UniformTypeIdentifiers

struct EdenDLCChoices: Codable, Hashable, Sendable {
    enum Mode: String, CaseIterable, Codable, Identifiable, Sendable {
        case emulator, packages, disabled
        var id: Self { self }
        var name: String {
            switch self {
            case .emulator: "跟随 Eden 配置"
            case .packages: "同时加载所选包"
            case .disabled: "关闭全部 DLC"
            }
        }
    }

    struct Package: Codable, Hashable, Identifiable, Sendable {
        let url: URL
        let titles: [UInt64]
        var enabled: Bool
        var id: URL { url }
    }

    let titleID: String
    var mode: Mode = .emulator
    var packages: [Package] = []

    var ready: Bool { mode != .packages || packages.contains(where: \.enabled) }

    var startup: EdenGameDLC? {
        guard let id = UInt64(titleID, radix: 16) else { return nil }
        switch mode {
        case .emulator: return nil
        case .disabled: return EdenGameDLC(titleID: id, mode: .disabled)
        case .packages:
            let enabled = packages.filter(\.enabled).map(\.url)
            return enabled.isEmpty ? nil : EdenGameDLC(titleID: id, mode: .additionalPackages(enabled))
        }
    }
}

@MainActor
struct SwitchDLCSheet: View {
    let game: Game
    let paths: StudioPaths
    let application: (ModernEngine) -> URL?
    let remember: (String, EdenDLCChoices?) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var engine: ModernEngine
    @State private var titleID: String
    @State private var preservesTitle: Bool
    @State private var storedEden: EdenDLCChoices?
    @State private var eden = EdenDLCChoices(titleID: "")
    @State private var savedEden = EdenDLCChoices(titleID: "")
    @State private var entries: [SwitchDLCItem] = []
    @State private var savedEntries: [SwitchDLCItem] = []
    @State private var store: RyubingDLCStore?
    @State private var profile: SwitchSystemProfile?
    @State private var supportedFile = false
    @State private var busy = false
    @State private var packageImport: Task<(archive: URL, entries: [SwitchDLCArchive.Entry]), Error>?
    @State private var successful = false
    @State private var notice: String?

    init(game: Game, paths: StudioPaths, application: @escaping (ModernEngine) -> URL?,
         remember: @escaping (String, EdenDLCChoices?) throws -> Void) {
        self.game = game
        self.paths = paths
        self.application = application
        self.remember = remember
        _engine = State(initialValue: game.switchEngine)
        let savedTitle = SwitchTitleID.normalize(game.switchDLCTitleID ?? "")
            ?? game.switchEdenDLC.map(\.titleID).flatMap(SwitchTitleID.normalize)
        _titleID = State(initialValue: savedTitle ?? "")
        _preservesTitle = State(initialValue: savedTitle != nil)
        _storedEden = State(initialValue: game.switchEdenDLC)
    }

    private var normalizedID: String? { SwitchTitleID.normalize(titleID) }
    private var titleInput: Binding<String> {
        Binding(get: { titleID }, set: { value in
            guard titleID != value else { return }
            preservesTitle = true
            titleID = value
        })
    }
    private var portable: Bool { profile?.usesPortableEdenConfiguration == true }
    private var dirty: Bool { engine == .eden ? eden != savedEden : entries != savedEntries }
    private var loaded: Bool { supportedFile && normalizedID != nil && profile != nil && !portable && (engine == .eden || store != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 3) {
                Text("管理 Switch DLC").font(.title2.weight(.semibold))
                Text(game.title).foregroundStyle(StudioTheme.secondary)
            }
            HStack(spacing: 14) {
                Picker("模拟器", selection: $engine) {
                    ForEach(ModernEngine.switchEngines, id: \.self) { Text($0.name).tag($0) }
                }
                LabeledContent("Title ID") {
                    TextField("Title ID", text: titleInput, prompt: Text("本体的 16 位编号"))
                        .labelsHidden()
                        .accessibilityLabel("Title ID")
                        .font(.system(.body, design: .monospaced))
                }
            }
            .disabled(busy || dirty)

            if !supportedFile {
                hint("DLC 管理适用于用标准 XCI 或含 NCA 的 NSP 启动的游戏。")
            } else if portable {
                hint("便携版 Eden 的 DLC 可在模拟器的 Add-Ons 中管理。")
            } else if normalizedID == nil {
                hint("可在模拟器的游戏详情中查看本体 Title ID。")
            } else if loaded {
                if engine == .eden {
                    Picker("启动时", selection: $eden.mode) {
                        ForEach(EdenDLCChoices.Mode.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(busy)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if engine == .eden { edenPackages }
                        else { ryubingPackages }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 190)
                .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                .disabled(busy)

                if engine == .eden {
                    hint(eden.ready
                         ? "Eden 会同时读取已安装的 DLC。选「关闭全部 DLC」可在下次启动时停用。"
                         : "请至少勾选一个 DLC 包，或更改启动选项。")
                } else {
                    hint("退出 Ryubing 后应用设置。下次启动游戏时读取勾选的 DLC。")
                }
            }

            if let notice {
                Text(notice).foregroundStyle(successful ? .primary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if portable { Button("打开 Eden", action: openEden).disabled(busy) }
                if loaded { Button("添加 DLC 包…", action: addPackage).disabled(busy) }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let packageImport { Button("取消导入") { packageImport.cancel() } }
                if dirty {
                    Button("撤销改动") {
                        eden = savedEden
                        entries = savedEntries
                        notice = nil
                    }
                    .disabled(busy)
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("应用", action: apply).buttonStyle(.borderedProminent)
                    .disabled(!loaded || !dirty || busy || (engine == .eden && !eden.ready))
            }
        }
        .padding(24)
        .font(.callout)
        .frame(width: 620)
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

    private var edenPackages: some View {
        Group {
            if eden.packages.isEmpty { emptyPackages }
            ForEach($eden.packages) { $package in
                HStack {
                    Toggle(package.url.lastPathComponent, isOn: $package.enabled)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    packageAvailability(package.url)
                    removeButton(package.url) {
                        eden.packages.removeAll { $0.url == package.url }
                        if !eden.ready { eden.mode = .emulator }
                    }
                }
                .padding(.vertical, 6)
                .help(package.url.path)
            }
        }
    }

    private var ryubingPackages: some View {
        let groups = Dictionary(grouping: entries, by: \.archive)
        var seen: Set<URL> = []
        let archives = entries.map(\.archive).filter { seen.insert($0).inserted }
        return Group {
            if archives.isEmpty { emptyPackages }
            ForEach(archives, id: \.self) { archive in
                HStack {
                    Text(archive.lastPathComponent).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 12)
                    packageAvailability(archive)
                    removeButton(archive) { entries.removeAll { $0.archive == archive } }
                }
                .padding(.top, 7)
                .help(archive.path)
                ForEach(groups[archive, default: []]) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { entries.first(where: { $0.id == item.id })?.enabled == true },
                        set: { enabled in
                            if let index = entries.firstIndex(where: { $0.id == item.id }) { entries[index].enabled = enabled }
                        }
                    ))
                    .font(.system(.callout, design: .monospaced))
                    .padding(.leading, 8)
                    .padding(.vertical, 4)
                    .help(item.ncaPath)
                }
            }
        }
    }

    private var emptyPackages: some View { hint("还没有登记 DLC 包。").padding(.vertical, 9) }

    private func hint(_ value: String) -> some View {
        Text(value).foregroundStyle(StudioTheme.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func packageAvailability(_ url: URL) -> some View {
        Group {
            if !FileManager.default.isReadableFile(atPath: url.path) { hint("文件不可读") }
        }
    }

    private func removeButton(_ archive: URL, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .accessibilityLabel("移除 \(archive.lastPathComponent) 的登记")
            .help("移除登记")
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
            titleID = [game.switchUpdateTitleID, game.switchSaveTitleID]
                .compactMap { $0.flatMap(SwitchTitleID.normalize) }.first ?? ""
        }
    }

    private func load() {
        notice = nil
        profile = nil
        store = nil
        eden = EdenDLCChoices(titleID: "")
        savedEden = eden
        entries = []
        savedEntries = []
        guard supportedFile else { return }
        guard let currentProfile = systemProfile(for: engine) else {
            report(ModernLaunchError.emulatorNotFound(engine))
            return
        }
        profile = currentProfile
        guard let id = normalizedID, !portable else { return }
        do {
            if engine == .eden {
                if let storedEden, storedEden.titleID == id { savedEden = storedEden }
                else { savedEden = EdenDLCChoices(titleID: id) }
                eden = savedEden
            } else if let native = RyubingDLCStore(profile: currentProfile.directory, titleID: id) {
                savedEntries = try native.load()
                entries = savedEntries
                store = native
            }
        } catch { report(error) }
    }

    private func addPackage() {
        guard !busy, let id = normalizedID.flatMap({ UInt64($0, radix: 16) }), let profile else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 DLC 包"
        panel.directoryURL = game.url.deletingLastPathComponent()
        panel.allowedContentTypes = SwitchAddOnImport.extensions.compactMap { UTType(filenameExtension: $0) }
        busy = true
        guard panel.runModal() == .OK, let selected = panel.url else {
            busy = false
            return
        }
        let base = game.url
        let paths = paths
        let isEden = engine == .eden
        let keys = profile.keys
        notice = nil
        let worker = Task.detached(priority: .userInitiated) {
            try SwitchAddOnImport.dlc(selected, game: base, titleID: id, keys: keys, requireDLCOnly: isEden, paths: paths)
        }
        packageImport = worker
        Task {
            defer {
                packageImport = nil
                busy = false
            }
            do {
                let imported = try await worker.value
                let url = imported.archive
                let matches = imported.entries
                if isEden {
                    if eden.packages.contains(where: { $0.url == url }) { return }
                    let titles = Set(matches.map(\.titleID))
                    if titles.count != matches.count || !titles.isDisjoint(with: eden.packages.flatMap(\.titles)) {
                        throw StudioError("这个包和已登记的包包含重复的 DLC。请先移除旧登记。")
                    }
                    eden.packages.append(.init(url: url, titles: titles.sorted(), enabled: true))
                    if eden.mode == .emulator { eden.mode = .packages }
                } else {
                    for match in matches where !entries.contains(where: { $0.archive == url && $0.ncaPath == match.path }) {
                        let enabled = !entries.contains { $0.titleID == match.titleID && $0.enabled }
                        entries.append(.init(archive: url, titleID: match.titleID, ncaPath: match.path, enabled: enabled))
                    }
                }
            } catch is CancellationError {
                successful = true
                notice = "已取消导入。"
            } catch let error as SwitchContainerInspection.Issue {
                report(StudioError("无法读取 DLC 包的文件表（\(error.rawValue)）。"))
            } catch { report(error) }
        }
    }

    private func apply() {
        guard let id = normalizedID, loaded else { return }
        let selected = entries
        let previous = savedEntries
        let native = store
        let override = application(engine)
        let choices = eden
        busy = true
        Task {
            defer { busy = false }
            do {
                if let native {
                    try remember(id, nil)
                    try await ModernLauncher.withRyubingClosed(using: override) {
                        try native.save(selected, previous: previous)
                    }
                    savedEntries = selected
                } else {
                    try remember(id, choices)
                    storedEden = choices
                    savedEden = choices
                }
                preservesTitle = true
                successful = true
                notice = "已保存。下次启动游戏时生效。"
            } catch { report(error) }
        }
    }

    private func openEden() {
        busy = true
        Task {
            defer { busy = false }
            do { try await ModernLauncher.openSwitchSettings(for: .eden, using: application(.eden)) }
            catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        successful = false
        notice = error.localizedDescription
    }
}

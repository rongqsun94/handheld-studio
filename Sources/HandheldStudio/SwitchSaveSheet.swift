import AppKit
import ModernPlatforms
import SwiftUI

@MainActor
struct SwitchSaveSheet: View {
    let game: Game
    let libraryGames: [Game]
    let paths: StudioPaths
    let engineOverride: (ModernEngine) -> URL?
    let rememberTitle: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var titleID = ""
    @State private var model: SwitchSaveTransfer?
    @State private var sources: [SwitchSaveTransfer.Source] = []
    @State private var slots: [SwitchSaveTransfer.Slot] = []
    @State private var source: SwitchSaveTransfer.Source?
    @State private var destination: URL?
    @State private var refreshCount = 0
    @State private var busy = false
    @State private var scanning = false
    @State private var backup: SwitchSaveTransfer.Backup?
    @State private var message: String?
    @State private var failed = false

    private var cleanTitle: String? { SwitchTitleID.normalize(titleID) }
    private var chosenTarget: SwitchSaveTransfer.Slot? { slots.first { $0.id == destination } }
    private var sourceSlot: SwitchSaveTransfer.Slot? {
        if case .slot(let slot) = source { return slot }
        return nil
    }
    private var hasBackups: Bool {
        sources.contains { item in
            if case .backup = item { return true }
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("迁移 Switch 游戏内存档").font(.title2.weight(.semibold))
                Text(game.title).foregroundStyle(StudioTheme.secondary).lineLimit(1)
            }
            HStack {
                LabeledContent("Title ID") {
                    TextField("Title ID", text: $titleID, prompt: Text("16 位十六进制"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                }
                Button("刷新存档") { refreshCount += 1 }.disabled(cleanTitle == nil)
            }
            .disabled(busy)

            if cleanTitle == nil {
                Text("可在模拟器中查看游戏本体的 Title ID。")
                    .foregroundStyle(StudioTheme.secondary)
            } else if scanning {
                ProgressView("正在查找账户存档…").controlSize(.small)
            } else if model != nil {
                Picker("来源", selection: $source) {
                    Text("选择游戏存档或备份").tag(nil as SwitchSaveTransfer.Source?)
                    ForEach(sources, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                .disabled(sources.isEmpty || busy)
                Picker("目标", selection: $destination) {
                    Text("选择目标账户").tag(nil as URL?)
                    ForEach(slots) { slot in
                        Text(slot.label).tag(Optional(slot.id)).disabled(slot.id == sourceSlot?.id)
                    }
                }
                .disabled(slots.isEmpty || busy)
                if slots.count < 2 && !hasBackups {
                    Text("先用目标账户打开这款游戏并创建游戏内存档。联机账户请在相同的游戏组合中打开一次。")
                        .foregroundStyle(StudioTheme.secondary)
                }
            }

            Text("退出游戏和联机窗口后，可在单人账户和联机玩家之间复制进度。目标原有进度会自动备份。")
                .foregroundStyle(StudioTheme.secondary).fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message).foregroundStyle(failed ? Color.red : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let backup {
                    Button("在 Finder 显示备份") { NSWorkspace.shared.activateFileViewerSelecting([backup.folder]) }
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(actionLabel, action: copySave)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || scanning || source == nil || chosenTarget == nil || sourceSlot?.id == destination)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 520)
        .interactiveDismissDisabled(busy)
        .onAppear {
            titleID = game.switchSaveTitleID.flatMap(SwitchTitleID.normalize) ?? ""
        }
        .task { await detectTitleID() }
        .onChange(of: source) { _, selected in
            if case .backup(let backup) = selected {
                destination = slots.first(where: backup.matchesOrigin)?.id
            } else {
                chooseDestination()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !busy { refreshCount += 1 }
        }
        .task(id: [cleanTitle ?? "", String(refreshCount)]) { await refresh() }
    }

    private var actionLabel: String {
        if case .backup = source { return "恢复备份" }
        return chosenTarget?.hasSave == true ? "备份并复制" : "复制存档"
    }

    private func chooseDestination() {
        if let destination, slots.contains(where: { $0.id == destination && $0.id != sourceSlot?.id }) { return }
        let soloTargets = slots.filter { $0.wireless == nil && $0.id != sourceSlot?.id }
        let otherEngine = soloTargets.first { $0.engine != (sourceSlot?.engine ?? game.switchEngine) }
        destination = otherEngine?.id ?? soloTargets.first?.id
    }

    private func profile(for engine: ModernEngine) -> SwitchSystemProfile? {
        guard let app = ModernLauncher.installedApplication(for: engine, override: engineOverride(engine)) else { return nil }
        return SwitchSystemProfile(engine: engine, application: app, game: game.url,
                                   ryubingHomebrewProfile: paths.ryubingHomebrewProfile)
    }

    private func detectTitleID() async {
        guard titleID.isEmpty, game.switchSaveTitleID.flatMap(SwitchTitleID.normalize) == nil else { return }
        let engines = [game.switchEngine] + ModernEngine.switchEngines.filter { $0 != game.switchEngine }
        let profiles = engines.compactMap(profile(for:))
        for profile in profiles.map(Optional.some) + [nil] {
            let detected = await SwitchTitleID.detect(for: game, profile: profile, allowStandalone: true)
            guard !Task.isCancelled, titleID.isEmpty else { return }
            if let detected { titleID = detected; return }
        }
        let remembered = [game.switchUpdateTitleID, game.switchDLCTitleID].compactMap { $0 }
            + Array(game.switchModTitleIDs?.values ?? [:].values)
        let hints = Set(remembered.compactMap(SwitchTitleID.normalize))
        if hints.count == 1, let hint = hints.first { titleID = hint }
    }

    private func transfer(for titleID: String) -> SwitchSaveTransfer? {
        let profiles = ModernEngine.switchEngines.compactMap { engine in profile(for: engine).map { (engine, $0) } }
        let lookup = Dictionary(uniqueKeysWithValues: profiles)
        let backupRoot = paths.gameDirectory(game).appending(path: "Switch Save Backups", directoryHint: .isDirectory)
        let lockRoot = paths.system.appending(path: "Switch Save Locks", directoryHint: .isDirectory)
        let wireless = SwitchWirelessSaveProfile.candidates(for: game, games: libraryGames, paths: paths)
        return SwitchSaveTransfer(titleID: titleID, eden: lookup[.eden], ryubing: lookup[.ryubing],
                                  wirelessProfiles: wireless, backupRoot: backupRoot, lockRoot: lockRoot)
    }

    private func refresh() async {
        guard let title = cleanTitle, let candidate = transfer(for: title) else {
            model = nil
            sources = []
            slots = []
            source = nil
            destination = nil
            scanning = false
            return
        }
        scanning = true
        let result = await Task.detached {
            Result { (try candidate.slots(), try candidate.backups()) }
        }.value
        guard !Task.isCancelled else { return }
        scanning = false
        switch result {
        case .success(let (found, saved)):
            model = candidate
            slots = found
            sources = found.filter(\.hasSave).map(SwitchSaveTransfer.Source.slot) + saved.map(SwitchSaveTransfer.Source.backup)
            if source.map(sources.contains) != true {
                let soloSources = found.filter { $0.hasSave && $0.wireless == nil }
                source = (soloSources.first { $0.engine == game.switchEngine } ?? soloSources.first)
                    .map(SwitchSaveTransfer.Source.slot) ?? saved.first.map(SwitchSaveTransfer.Source.backup)
            }
            if case .backup(let backup) = source {
                if destination == nil { destination = slots.first(where: backup.matchesOrigin)?.id }
            } else {
                chooseDestination()
            }
        case .failure(let error):
            model = nil
            failed = true
            message = RuntimeAlerts.message(for: error)
        }
    }

    private func copySave() {
        guard let model, model.titleID == cleanTitle, let source, let destination = chosenTarget else { return }
        busy = true
        message = nil
        backup = nil
        Task {
            defer { busy = false }
            do {
                try rememberTitle(model.titleID)
                backup = try await ModernLauncher.withSwitchEnginesClosed(eden: engineOverride(.eden), ryubing: engineOverride(.ryubing)) {
                    try model.copy(from: source, to: destination)
                }
                failed = false
                message = backup == nil ? "已复制游戏内存档。" : "已复制游戏内存档，并备份目标原有进度。"
                await refresh()
            } catch {
                failed = true
                message = RuntimeAlerts.message(for: error)
            }
        }
    }
}

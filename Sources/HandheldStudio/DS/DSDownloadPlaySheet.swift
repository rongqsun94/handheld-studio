import AppKit
import SwiftUI

@MainActor
struct DSDownloadPlaySheet: View {
    let host: Game
    let sources: [Game]
    let paths: StudioPaths
    let launch: (Game, Bool) async throws -> Void
    let adopt: (Game) async throws -> Void
    let selectSaves: (Game, DSDownloadPlayAdoption, DSDownloadPlaySelection) async throws -> Void
    let migrationChain: (Game, DSDownloadPlayAdoption) -> DSMigrationChain?
    let selectChain: (Game, DSDownloadPlayAdoption, DSDownloadPlaySelection) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Game.ID?
    @State private var busy = false
    @State private var failure: String?
    @State private var adopted = false
    @State private var selectedRecord: UUID?

    private var source: Game? { sources.first { $0.id == selection } ?? sources.first }
    private var files: DSDownloadPlaySaves? { source.map { DSDownloadPlaySaves(paths: paths, host: host, source: $0) } }
    private var hasWorkspace: Bool {
        files.map { FileManager.default.fileExists(atPath: $0.directory.path) } ?? false
    }
    private var hasSaves: Bool {
        guard let files else { return false }
        return (1...2).allSatisfy { FileManager.default.isReadableFile(atPath: files.role($0).appending(path: "Game.sav").path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("DS 下载游玩").font(.title2.weight(.semibold))
            LabeledContent("主机（目标游戏）", value: host.title)
            Picker("接收端（来源卡带）", selection: Binding(get: { source?.id }, set: { selection = $0 })) {
                ForEach(sources) { Text($0.title).tag(Optional($0.id)) }
            }
            .disabled(busy)
            Text("在主机的游戏内开始传送，再到接收端的 DS 系统菜单点「DS 下载游玩」。")
                .fixedSize(horizontal: false, vertical: true)
            Text("接收端使用原版 DS 或 DS Lite 的 BIOS 和可启动固件，可在侧栏的「DS 系统资料」导入。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if hasWorkspace {
                Divider()
                Text("两端在各自游戏里保存并退出后，可一起采用会话进度。原单人存档会保留。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("采用两份会话存档") { useSaves() }.disabled(busy || adopted || !hasSaves)
                    Menu("会话管理") {
                        Button("打开会话存档目录") {
                            if let files { NSWorkspace.shared.activateFileViewerSelecting([files.directory]) }
                        }
                        Button("从当前单人进度新建会话") { start(fresh: true) }
                    }
                    .disabled(busy)
                    .fixedSize()
                }
            }
            if let source { history(for: source) }
            if let failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if adopted { Text("两款游戏下次单人启动时会使用这次会话的存档。").foregroundStyle(.green) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(hasWorkspace ? "打开会话" : "打开两个窗口") { start(fresh: false) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || source == nil)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 478)
        .tint(StudioTheme.orange)
        .interactiveDismissDisabled(busy)
        .onChange(of: source?.id) { _, _ in
            failure = nil
            adopted = false
            selectedRecord = nil
        }
    }

    @ViewBuilder
    private func history(for source: Game) -> some View {
        let records = (host.dsDownloadPlayAdoptions ?? []).filter { $0.sourceID == source.id }.reversed()
        let selected = records.first { $0.profile == selectedRecord }
            ?? records.first { $0.selection(host: host, source: source) != nil || migrationChain(source, $0)?.selection != nil }
            ?? records.first
        if let selected {
            Divider()
            if records.count > 1 {
                Picker("迁移记录", selection: Binding(get: { selected.profile }, set: { value in
                    selectedRecord = value
                    failure = nil
                })) {
                    ForEach(Array(records.enumerated()), id: \.element.profile) { index, record in
                        let date = record.date?.formatted(date: .abbreviated, time: .standard)
                        Text(date.map { "第 \(records.count - index) 次 · \($0)" } ?? "第 \(records.count - index) 次迁移")
                            .tag(record.profile)
                    }
                }
                .disabled(busy)
            }
            let chain = migrationChain(source, selected)
            if let current = selected.selection(host: host, source: source) {
                HStack {
                    LabeledContent("两款 DS 游戏", value: current == .migrated ? "迁移后" : "采用前")
                    Button(current == .migrated ? "恢复采用前的进度" : "切回迁移后进度") {
                        changeSaves(for: source.id) {
                            try await selectSaves(source, selected, current == .migrated ? .previous : .migrated)
                        }
                    }
                    .disabled(busy)
                }
            } else if chain?.selection == nil {
                Text("这两款 DS 游戏当前选用了其他进度。")
                    .foregroundStyle(.secondary)
            }
            if let chain, let current = chain.selection {
                LabeledContent("整段迁移", value: "\(chain.gba.title) → \(source.title) → \(host.title)")
                Button(current == .migrated ? "恢复整段迁移前的进度" : "切回整段迁移后进度") {
                    changeSaves(for: source.id) {
                        try await selectChain(source, selected, current == .migrated ? .previous : .migrated)
                    }
                }
                .disabled(busy)
            }
        }
    }

    private func start(fresh: Bool) {
        guard !busy, let source else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await launch(source, fresh)
                dismiss()
            } catch is CancellationError {
                return
            } catch { failure = RuntimeAlerts.message(for: error) }
        }
    }

    private func useSaves() {
        guard let source else { return }
        changeSaves(for: source.id, adopting: true) { try await adopt(source) }
    }

    private func changeSaves(for sourceID: Game.ID, adopting: Bool = false,
                             operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
                guard source?.id == sourceID else { return }
                adopted = adopting
                if adopting { selectedRecord = nil }
            } catch is CancellationError {
                return
            } catch {
                if source?.id == sourceID { failure = RuntimeAlerts.message(for: error) }
            }
        }
    }
}

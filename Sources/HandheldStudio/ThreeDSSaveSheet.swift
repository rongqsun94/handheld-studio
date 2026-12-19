import AppKit
import ModernPlatforms
import SwiftUI

private extension ThreeDSSaveLocation {
    var label: String {
        switch self {
        case .builtIn: "内置 Azahar"
        case .standalone: "独立 Azahar"
        case .compatibility: "Azahar \(AzaharCompatibility.version)"
        case .manual: "自选 Azahar SD 卡目录"
        case .recovered(let card): "其他内置目录（\(card.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent.prefix(8))）"
        case .wireless(let profile): profile.label
        case .backup(let folder): "备份 · \(folder.lastPathComponent.dropFirst(17))"
        }
    }
}

@MainActor
struct ThreeDSSaveSheet: View {
    typealias Location = ThreeDSSaveLocation
    private enum Side { case source, destination }

    let game: Game
    let discover: () async throws -> ThreeDSSaveChoices
    let copy: (ThreeDSSaveChoices, Location, Location, URL?, URL?) async throws -> (backup: URL?, backups: [URL])
    @Environment(\.dismiss) private var dismiss
    @State private var choices: ThreeDSSaveChoices?
    @State private var source = Location.builtIn
    @State private var destination = Location.compatibility
    @State private var manualSource: URL?
    @State private var manualDestination: URL?
    @State private var savedBackups: [Location] = []
    @State private var backup: URL?
    @State private var result: String?
    @State private var loading = true
    @State private var busy = false

    private var restoresBackup: Bool {
        if case .backup = source { return true }
        return false
    }

    private var standardLocations: [Location] {
        choices?.standaloneApplication == nil ? [.builtIn, .compatibility, .manual] : [.builtIn, .standalone, .compatibility, .manual]
    }

    private var wirelessCards: [Location] { choices?.wirelessProfiles.map(Location.wireless) ?? [] }

    private var validSelection: Bool {
        choices != nil && (source != destination || source == .manual) &&
        (source != .manual || manualSource != nil) && (destination != .manual || manualDestination != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("迁移 3DS 游戏内存档").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text(game.title).font(.headline)
                if let choices {
                    Text(choices.archive.titleID.uppercased()).font(.caption.monospaced()).foregroundStyle(StudioTheme.secondary)
                }
            }
            if let choices {
                Picker("来源", selection: $source) {
                    ForEach(standardLocations + wirelessCards + choices.recoveredCards.map(Location.recovered) + savedBackups,
                            id: \.self) { Text($0.label).tag($0) }
                }
                .disabled(busy)
                if source == .manual { manualCardPicker(.source) }
                Picker("目标", selection: $destination) {
                    ForEach(standardLocations + wirelessCards, id: \.self) { Text($0.label).tag($0) }
                }
                .disabled(busy)
                if destination == .manual { manualCardPicker(.destination) }
                if wirelessCards.isEmpty {
                    Text("先打开一次对应的 3DS 本地无线组合，关闭两扇 Azahar 窗口后即可选择玩家档位。")
                        .font(.callout).foregroundStyle(StudioTheme.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if loading {
                ProgressView("正在查找 3DS 存档…").controlSize(.small)
            }
            Text("退出游戏和联机窗口后再复制。目标已有存档会自动备份，可在「来源」中选取备份恢复。")
                .font(.callout).foregroundStyle(StudioTheme.secondary)
            if let result { Text(result).font(.callout).textSelection(.enabled) }
            HStack {
                if let backup {
                    Button("显示原存档备份") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(restoresBackup ? "恢复备份" : "复制存档", action: copySave)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !validSelection)
            }
        }
        .padding(24)
        .frame(width: 510)
        .interactiveDismissDisabled(busy)
        .task {
            defer { loading = false }
            do {
                let found = try await discover()
                guard !Task.isCancelled else { return }
                choices = found
                if found.standaloneApplication != nil { destination = .standalone }
                savedBackups = found.backups.map(Location.backup)
            } catch is CancellationError {
                return
            } catch { result = RuntimeAlerts.message(for: error) }
        }
    }

    private func manualCardPicker(_ side: Side) -> some View {
        let choice = side == .source ? manualSource : manualDestination
        return VStack(alignment: .leading, spacing: 4) {
            Button(side == .source ? "选择来源 SD 卡目录…" : "选择目标 SD 卡目录…") { chooseSDCard(side, current: choice) }
                .disabled(busy)
            if let choice { Text(choice.path).font(.caption).textSelection(.enabled) }
        }
    }

    private func chooseSDCard(_ side: Side, current: URL?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "选择独立 Azahar 的 SDMC 目录，其中包含 Nintendo 3DS 文件夹。"
        let known = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Azahar/sdmc")
        panel.directoryURL = current ?? known
        if panel.runModal() == .OK {
            if side == .source { manualSource = panel.url }
            else { manualDestination = panel.url }
        }
    }

    private func copySave() {
        guard !busy, let choices, validSelection else { return }
        backup = nil
        result = nil
        let from = source
        let to = destination
        let sourceSelection = from == .manual ? manualSource : nil
        let destinationSelection = to == .manual ? manualDestination : nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let copied = try await copy(choices, from, to, sourceSelection, destinationSelection)
                backup = copied.backup
                savedBackups = copied.backups.map(Location.backup)
                result = backup == nil ? "存档已复制。" : "存档已复制，目标原有存档已备份。"
            } catch is CancellationError {
                return
            } catch { result = RuntimeAlerts.message(for: error) }
        }
    }
}

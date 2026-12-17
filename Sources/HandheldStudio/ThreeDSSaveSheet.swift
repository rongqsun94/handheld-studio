import AppKit
import ModernPlatforms
import SwiftUI

@MainActor
struct ThreeDSSaveSheet: View {
    private enum Location: Hashable, Sendable {
        case builtIn, standalone, compatibility, manual
        case recovered(URL)
        case wireless(ThreeDSWirelessSaveProfile)
        case backup(URL)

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

        var wirelessRoot: URL? {
            if case .wireless(let profile) = self { return profile.root }
            return nil
        }

        func sdCard(builtIn: URL, compatibility: URL, standalone: URL?, manual: URL?) throws -> URL {
            switch self {
            case .builtIn: return builtIn
            case .recovered(let card), .backup(let card): return card
            case .wireless(let profile): return try profile.sdCard()
            case .standalone:
                guard let standalone else { throw ModernLaunchError.emulatorNotFound(.azahar) }
                return try AzaharSDCard.standalone(application: standalone)
            case .compatibility: return try AzaharSDCard.compatibility(profile: compatibility, allowCustomStorage: false)
            case .manual:
                guard let manual else { throw StudioError("请选择 Azahar 的 SDMC 目录。") }
                return try AzaharSDCard.validateSelection(manual)
            }
        }
    }

    private enum Side { case source, destination }

    let game: Game
    let games: [Game]
    let save: ThreeDSSave
    let paths: StudioPaths
    let application: URL?
    let canCopy: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var source = Location.builtIn
    @State private var destination = Location.compatibility
    @State private var standaloneApplication: URL?
    @State private var manualSource: URL?
    @State private var manualDestination: URL?
    @State private var recoveredCards: [Location] = []
    @State private var wirelessCards: [Location] = []
    @State private var savedBackups: [Location] = []
    @State private var backup: URL?
    @State private var result: String?
    @State private var busy = false

    private var backupsDirectory: URL {
        paths.gameDirectory(game).appending(path: "3DS Save Backups", directoryHint: .isDirectory)
    }

    private var restoresBackup: Bool {
        if case .backup = source { return true }
        return false
    }

    private var standardLocations: [Location] {
        standaloneApplication == nil ? [.builtIn, .compatibility, .manual] : [.builtIn, .standalone, .compatibility, .manual]
    }

    private var validSelection: Bool {
        (source != destination || source == .manual) &&
        (source != .manual || manualSource != nil) && (destination != .manual || manualDestination != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("迁移 3DS 游戏内存档").font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text(game.title).font(.headline)
                Text(save.titleID.uppercased()).font(.caption.monospaced()).foregroundStyle(StudioTheme.secondary)
            }
            Picker("来源", selection: $source) {
                ForEach(standardLocations + wirelessCards + recoveredCards + savedBackups, id: \.self) {
                    Text($0.label).tag($0)
                }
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
        .onAppear {
            standaloneApplication = ModernLauncher.installedApplication(for: .azahar, override: application)
            if standaloneApplication != nil { destination = .standalone }
            recoveredCards = save.otherBuiltInCards(for: game, paths: paths).map(Location.recovered)
            wirelessCards = ThreeDSWirelessSaveProfile.candidates(for: game, games: games, paths: paths).map(Location.wireless)
            savedBackups = save.backupCards(in: backupsDirectory).map(Location.backup)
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
        backup = nil
        result = nil
        let from = source
        let to = destination
        let builtIn = paths.azaharBuiltInSDCard(for: game)
        let compatibility = paths.azaharCompatibilityProfile
        let standalone = standaloneApplication
        let sourceSelection = from == .manual ? manualSource : nil
        let destinationSelection = to == .manual ? manualDestination : nil
        let backups = backupsDirectory
        let savesDirectory = paths.gameSavesDirectory
        let wirelessRoots = [from.wirelessRoot, to.wirelessRoot].compactMap { $0 }
        let archive = save
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard canCopy() else {
                result = "请退出正在运行的 3DS 游戏和 Azahar，再复制存档。"
                return
            }
            do {
                backup = try await ModernLauncher.withAzaharClosed(using: standalone ?? application, updating: {
                    let scoped = [sourceSelection, destinationSelection].compactMap { $0 }
                        .filter { $0.startAccessingSecurityScopedResource() }
                    defer { for url in scoped.reversed() { url.stopAccessingSecurityScopedResource() } }
                    return try LocalWirelessSession.withIdleThreeDSProfiles(wirelessRoots) {
                        let sourceCard = try from.sdCard(builtIn: builtIn, compatibility: compatibility,
                                                       standalone: standalone, manual: sourceSelection)
                        let destinationCard = try to.sdCard(builtIn: builtIn, compatibility: compatibility,
                                                          standalone: standalone, manual: destinationSelection)
                        return try archive.copy(from: sourceCard, to: destinationCard, backups: backups,
                                                savesDirectory: savesDirectory)
                    }
                })
                savedBackups = save.backupCards(in: backupsDirectory).map(Location.backup)
                result = backup == nil ? "存档已复制。" : "存档已复制，目标原有存档已备份。"
            } catch { result = error.localizedDescription }
        }
    }
}

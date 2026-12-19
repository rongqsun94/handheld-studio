import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct CableLinkSheet: View {
    private enum AdoptionTarget: Hashable {
        case both, first, second

        var title: String {
            switch self {
            case .both: "两位玩家"
            case .first: "玩家 1"
            case .second: "玩家 2"
            }
        }

        var sides: [CableSaveSide] {
            switch self {
            case .both: [.player1, .player2]
            case .first: [.player1]
            case .second: [.player2]
            }
        }
    }

    let cable: LinkCable
    let first: Game
    let games: [Game]
    let paths: StudioPaths
    let launch: (Game, CableLinkRequest) async throws -> Void
    let adopt: (Game, Game, [CableSaveSide]) async throws -> Void
    let select: (CableSaveSelection, Game, Game) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var opponent: Game.ID?
    @State private var firstSave: URL?
    @State private var secondSave: URL?
    @State private var infraredOnly = false
    @State private var wirelessAdapter = false
    @State private var errorMessage: String?
    @State private var saveMessage: String?
    @State private var adoptionTarget: AdoptionTarget?
    @State private var busy = false

    private var host: Game { games.first { $0.id == first.id } ?? first }

    private var second: Game? {
        games.first { $0.id == opponent } ?? games.first(where: { $0.id != first.id }) ?? games.first
    }

    private var supportsInfrared: Bool { first.platform == .gbc && second?.platform == .gbc }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(cable == .gameBoyAdvance ? "GBA 双人联机" : cable.title)
                .font(.title2.weight(.semibold))
            LabeledContent("玩家 1", value: host.title)
            Picker("玩家 2", selection: Binding(
                get: { second?.id },
                set: {
                    opponent = $0
                    secondSave = nil
                    adoptionTarget = nil
                    errorMessage = nil
                    saveMessage = nil
                    if !supportsInfrared { infraredOnly = false }
                }
            )) {
                ForEach(games) { game in
                    Text(game.id == first.id ? "\(game.title)（同一游戏）" : game.title)
                        .tag(Optional(game.id))
                }
            }
            if supportsInfrared {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("连接方式", selection: $infraredOnly) {
                        Text("联机线").tag(false)
                        Text("仅红外").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Text("《宝可梦 金／银／水晶》的「神秘礼物」解锁后可在游戏标题菜单中通过红外交换礼物。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if cable == .gameBoyAdvance {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("连接方式", selection: $wirelessAdapter) {
                        Text("联机线").tag(false)
                        Text("无线适配器").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Text("使用无线适配器时，请在支持的游戏里进入无线通信菜单。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            saveRow("玩家 1 存档", selection: $firstSave)
            saveRow("玩家 2 存档", selection: $secondSave)
            Text("联机进度独立保存。首次启动会复制兼容的单人存档，也可以为两位玩家各选一份。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let second { adoptionControls(for: second) }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            if let saveMessage {
                Text(saveMessage).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始联机") {
                    guard !busy, let second else { return }
                    let first = host
                    let request = CableLinkRequest(opponent: second, firstSave: firstSave, secondSave: secondSave,
                                                   infraredOnly: supportsInfrared && infraredOnly,
                                                   wirelessAdapter: cable == .gameBoyAdvance && wirelessAdapter)
                    busy = true
                    errorMessage = nil
                    Task {
                        defer { busy = false }
                        do {
                            try await launch(first, request)
                            dismiss()
                        } catch is CancellationError {
                            return
                        } catch { errorMessage = RuntimeAlerts.message(for: error) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(second == nil)
            }
        }
        .padding(24)
        .frame(width: 455)
        .tint(StudioTheme.orange)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder
    private func adoptionControls(for second: Game) -> some View {
        let work = CableLinkSaves(paths: paths, cable: cable, first: host, second: second)
        let hasFirst = work.hasSave(.player1)
        let hasSecond = work.hasSave(.player2)
        let sameGame = host.id == second.id
        let targets: [AdoptionTarget] = [.both, .first, .second].filter { target in
            switch target {
            case .both: !sameGame && hasFirst && hasSecond
            case .first: hasFirst
            case .second: hasSecond
            }
        }
        let adoption = host.cableSaveAdoptions?.last(where: { $0.opponentID == second.id })
        let current = adoption?.selection(first: host, second: second)
        if !targets.isEmpty || current != nil {
            Divider()
            Text("联机存档").font(.headline)
            if !targets.isEmpty {
                let chosen = Binding<AdoptionTarget?>(get: {
                    if let adoptionTarget, targets.contains(adoptionTarget) { return adoptionTarget }
                    return sameGame ? nil : targets.first
                }, set: { adoptionTarget = $0 })
                HStack {
                    Picker("采用对象", selection: chosen) {
                        if sameGame { Text("请选择玩家").tag(Optional<AdoptionTarget>.none) }
                        ForEach(targets, id: \.self) { target in
                            Text(target.title).tag(Optional(target))
                        }
                    }
                    Button("采用联机存档") {
                        guard let target = chosen.wrappedValue else { return }
                        let first = host
                        updateSaves("已采用联机存档。", for: second.id) { try await adopt(first, second, target.sides) }
                    }
                    .disabled(chosen.wrappedValue == nil)
                }
            }
            if let current {
                Button(current == .adopted ? "恢复采用前的进度" : "切回联机进度") {
                    let first = host
                    let message = current == .adopted ? "已恢复采用前的进度。" : "已切回联机进度。"
                    updateSaves(message, for: second.id) { try select(current == .adopted ? .previous : .adopted, first, second) }
                }
            }
        }
    }

    private func updateSaves(_ message: String, for opponentID: Game.ID, perform: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        saveMessage = nil
        Task {
            defer { busy = false }
            do {
                try await perform()
                if second?.id == opponentID { saveMessage = message }
            } catch is CancellationError {
                return
            } catch {
                if second?.id == opponentID { errorMessage = RuntimeAlerts.message(for: error) }
            }
        }
    }

    private func saveRow(_ title: String, selection: Binding<URL?>) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.callout)
            Spacer()
            if let file = selection.wrappedValue {
                Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    selection.wrappedValue = nil
                } label: { Image(systemName: "xmark.circle") }
                    .accessibilityLabel("清除\(title)")
            }
            Button(selection.wrappedValue == nil ? "选择副本…" : "更换…") {
                let panel = NSOpenPanel()
                panel.message = cable == .gameBoyAdvance ? "选择 GBA 游戏内存档" : "选择 GB 或 GBC 游戏内存档"
                panel.allowedContentTypes = ["sav", "srm"].compactMap { UTType(filenameExtension: $0) }
                if panel.runModal() == .OK { selection.wrappedValue = panel.url }
            }
        }
    }
}

import SwiftUI

@MainActor
struct DSInfraredSheet: View {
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

    let first: Game
    let games: [Game]
    let paths: StudioPaths
    let launch: (Game, Game, DSLinkSaveProfiles.Start) async throws -> Void
    let adopt: (Game, Game, [CableSaveSide]) async throws -> Void
    let selectSaves: (CableSaveSelection, Game, Game, DSLinkSaveAdoption) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var opponent: Game.ID?
    @State private var startChoice: DSLinkSaveProfiles.Start = .resume
    @State private var inspectedOpponent: Game.ID?
    @State private var inspectedStatus: DSLinkSaveProfiles.Status?
    @State private var target: AdoptionTarget?
    @State private var historyID: UUID?
    @State private var busy = false
    @State private var failure: String?
    @State private var notice: String?

    private var host: Game { games.first { $0.id == first.id } ?? first }

    private var second: Game? {
        games.first { $0.id == opponent } ?? games.first { $0.id != host.id } ?? games.first
    }

    private var status: DSLinkSaveProfiles.Status? {
        inspectedOpponent == second?.id ? inspectedStatus : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("DS 卡带红外联机").font(.title2.weight(.semibold))
            LabeledContent("玩家 1", value: host.title)
            Picker("玩家 2", selection: Binding(get: { second?.id }, set: { opponent = $0 })) {
                ForEach(games) { game in
                    Text(game.id == host.id ? "\(game.title)（同一游戏）" : game.title).tag(Optional(game.id))
                }
            }
            .disabled(busy)
            if let status {
                Picker("联机进度", selection: $startChoice) {
                    Text("继续当前进度").tag(DSLinkSaveProfiles.Start.resume)
                    Text("从当前单人进度新建").tag(DSLinkSaveProfiles.Start.fresh)
                    ForEach(status.previous) { round in
                        Text("恢复 \(round.title)").tag(DSLinkSaveProfiles.Start.restore(round.id))
                    }
                }
                .disabled(busy)
                if !status.previous.isEmpty {
                    LabeledContent("当前联机进度", value: status.active.title)
                }
                Text("两位玩家各用自己的联机存档。首次打开或从单人进度新建时会复制兼容的单人存档。旧联机进度可以继续使用。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if status.needsLegacyVerification {
                    Text("如要采用旧联机存档，请先继续当前进度，再退出一次以确认存档大小。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let second { adoptionControls(second, available: status.availableSides) }
            }
            if let failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let notice {
                Text(notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("开始联机", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || second == nil || status == nil)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 478)
        .tint(StudioTheme.orange)
        .interactiveDismissDisabled(busy)
        .task(id: second?.id) { loadPair() }
    }

    @ViewBuilder
    private func adoptionControls(_ second: Game, available: Set<CableSaveSide>) -> some View {
        let sameGame = host.id == second.id
        let targets: [AdoptionTarget] = [.both, .first, .second].filter { option in
            (option != .both || !sameGame) && option.sides.allSatisfy(available.contains)
        }
        let history = Array((host.dsLinkSaveAdoptions ?? []).reversed().filter { $0.opponentID == second.id })
        let record = history.first { $0.profile == historyID }
            ?? history.first { $0.selection(first: host, second: second) != nil }
            ?? history.first
        if !targets.isEmpty || record != nil {
            Divider()
            Text("采用联机存档").font(.headline)
            if !targets.isEmpty {
                let choice = Binding<AdoptionTarget?>(get: {
                    if let target, targets.contains(target) { return target }
                    return sameGame ? nil : targets.first
                }, set: { target = $0 })
                HStack {
                    Picker("采用对象", selection: choice) {
                        if sameGame { Text("请选择玩家").tag(Optional<AdoptionTarget>.none) }
                        ForEach(targets, id: \.self) { option in
                            Text(option.title).tag(Optional(option))
                        }
                    }
                    Button("采用联机存档") {
                        guard let target = choice.wrappedValue else { return }
                        let first = host
                        changeSaves("下次单人启动会使用采用的联机存档。", for: second.id, resetHistory: true) {
                            try await adopt(first, second, target.sides)
                        }
                    }
                    .disabled(choice.wrappedValue == nil)
                }
                .disabled(busy)
            }
            if let record {
                if history.count > 1 {
                    Picker("采用记录", selection: Binding(get: { record.profile }, set: { historyID = $0 })) {
                        ForEach(Array(history.enumerated()), id: \.element.profile) { index, item in
                            Text("第 \(history.count - index) 次").tag(item.profile)
                        }
                    }
                    .disabled(busy)
                }
                if let selection = record.selection(first: host, second: second) {
                    Button(selection == .adopted ? "恢复采用前的进度" : "切回采用后的进度") {
                        let first = host
                        let next: CableSaveSelection = selection == .adopted ? .previous : .adopted
                        changeSaves(next == .previous ? "已恢复采用前的单人进度。" : "已切回采用后的进度。", for: second.id) {
                            try await selectSaves(next, first, second, record)
                        }
                    }
                    .disabled(busy)
                }
            }
        }
    }

    private func loadPair() {
        inspectedOpponent = nil
        inspectedStatus = nil
        failure = nil
        notice = nil
        startChoice = .resume
        target = nil
        historyID = nil
        guard let second else { return }
        do {
            inspectedStatus = try DSLinkSaveProfiles(paths: paths, first: host, second: second).status()
            inspectedOpponent = second.id
        } catch { failure = RuntimeAlerts.message(for: error) }
    }

    private func start() {
        guard !busy, let second else { return }
        let first = host
        let choice = startChoice
        busy = true
        failure = nil
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await launch(first, second, choice)
                dismiss()
            } catch is CancellationError {
                return
            } catch { failure = RuntimeAlerts.message(for: error) }
        }
    }

    private func changeSaves(_ message: String, for opponentID: Game.ID, resetHistory: Bool = false,
                             operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        notice = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
                guard second?.id == opponentID else { return }
                if resetHistory { historyID = nil }
                notice = message
            } catch is CancellationError {
                return
            } catch {
                if second?.id == opponentID { failure = RuntimeAlerts.message(for: error) }
            }
        }
    }
}

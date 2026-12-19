import SwiftUI

@MainActor
struct Slot2SaveSheet: View {
    private struct Record: Identifiable {
        let adoption: Slot2SaveAdoption
        let source: Game
        var id: UUID { adoption.profile }
    }

    let host: Game
    let gbaGames: [Game]
    let update: (Slot2Library.Action) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedRecord: UUID?
    @State private var status: String?
    @State private var error: String?
    @State private var busy = false

    private var records: [Record] {
        (host.slot2SaveAdoptions ?? []).reversed().compactMap { adoption in
            gbaGames.first(where: { $0.id == adoption.seed.sourceID }).map { Record(adoption: adoption, source: $0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("双卡迁移存档").font(.title2.weight(.semibold))
            LabeledContent("DS 游戏", value: host.title)
            if let pair = host.slot2?.pair {
                if let source = gbaGames.first(where: { $0.id == pair.sourceID }) {
                    LabeledContent("已插入的 GBA 游戏", value: source.title)
                    Text("在游戏内完成迁移并保存，退出游戏后采用两张卡带写入的进度。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("采用双卡迁移存档") {
                        perform("已采用双卡迁移存档。", action: .adopt(host: host, source: source))
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Text("找不到当前双卡会话对应的 GBA 游戏条目。")
                        .foregroundStyle(.secondary)
                }
            }
            if let record = records.first(where: { $0.id == selectedRecord }) ?? records.first {
                Divider()
                if records.count > 1 {
                    Picker("迁移记录", selection: Binding(get: { record.id }, set: { selectedRecord = $0 })) {
                        ForEach(records) { item in
                            Text("\(item.source.title) · \(item.adoption.date.formatted(date: .abbreviated, time: .standard))")
                                .tag(item.id)
                        }
                    }
                } else {
                    LabeledContent("迁移记录", value: record.source.title)
                }
                if let current = record.adoption.selection(host: host, source: record.source) {
                    Button(current == .migrated ? "恢复迁移前的进度" : "切回迁移后进度") {
                        let message = current == .migrated ? "已恢复迁移前的进度。" : "已切回迁移后进度。"
                        perform(message, action: .select(current == .migrated ? .previous : .migrated,
                                                         adoption: record.adoption, host: host, source: record.source))
                    }
                } else {
                    Text("这两款游戏当前选用了其他进度。")
                        .foregroundStyle(.secondary)
                }
            } else if host.slot2?.pair == nil {
                Text("找不到迁移记录对应的 GBA 游戏条目。")
                    .foregroundStyle(.secondary)
            }
            if let status { Text(status).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 465)
        .tint(StudioTheme.orange)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private func perform(_ message: String, action: Slot2Library.Action) {
        guard !busy else { return }
        error = nil
        status = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await update(action)
                if case .adopt = action { selectedRecord = nil }
                status = message
            } catch is CancellationError {
                return
            } catch {
                self.error = RuntimeAlerts.message(for: error)
            }
        }
    }
}

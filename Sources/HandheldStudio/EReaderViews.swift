import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct EReaderLinkSheet: View {
    let game: Game
    let readers: [Game]
    let launch: (Game) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Game.ID?
    @State private var errorMessage: String?

    var body: some View {
        let readers = readers.filter { EReaderCartridge.canLink($0, to: game) }
        let region = EReaderCartridge.region(of: game)
        let reader = readers.first { $0.id == selected } ??
            readers.first { EReaderCartridge.region(of: $0) == region } ?? readers.first
        VStack(alignment: .leading, spacing: 14) {
            Text("连接 e-Reader").font(.title2.weight(.semibold))
            LabeledContent("游戏 · 玩家 1", value: game.title)
            if reader == nil {
                Text(EReaderCartridge.requiresJapaneseReader(game)
                     ? "这款日版宝可梦需要日版 Card e-Reader+ 联机。请将读卡器卡带备份导入游戏库。"
                     : "先把自备的 Card e-Reader+ 或美版 e-Reader 卡带备份导入游戏库。")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("读卡器 · 玩家 2", selection: Binding(get: { reader?.id }, set: { selected = $0 })) {
                    ForEach(readers) { Text($0.title).tag(Optional($0.id)) }
                }
                Text(EReaderCartridge.sharesGameSave(game) ? "两端使用各自的常规游戏存档。" : "这对卡带的联机进度独立保存。")
                    .foregroundStyle(.secondary)
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("连接并启动") {
                    guard let reader else { return }
                    do {
                        try launch(reader)
                        dismiss()
                    } catch { errorMessage = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(reader == nil)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 430)
    }
}

@MainActor
struct EReaderScanSheet: View {
    @ObservedObject var runtime: Runtime
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPlayer: Int?
    @State private var cards: [EReaderCard] = []
    @State private var importing = false
    @State private var errorMessage: String?

    private var player: Int? { selectedPlayer ?? runtime.eReaderPlayers.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加 e-Reader 点码").font(.title2.weight(.semibold))
            if runtime.eReaderPlayers.count > 1 {
                Picker("读卡器", selection: Binding(get: { player }, set: { selectedPlayer = $0 })) {
                    ForEach(runtime.eReaderPlayers, id: \.self) { port in
                        Text("玩家 \(port + 1)").tag(Optional(port))
                    }
                }
            }
            Text("添加单条点码的 RAW、BIN 或单色 BMP。多条点码按列表顺序读入。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !cards.isEmpty {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            HStack(spacing: 9) {
                                Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                                Text(card.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button { cards.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }
                                    .accessibilityLabel("上移 \(card.name)").disabled(index == 0)
                                Button { cards.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }
                                    .accessibilityLabel("下移 \(card.name)").disabled(index == cards.count - 1)
                                Button { cards.remove(at: index) } label: { Image(systemName: "xmark") }
                                    .accessibilityLabel("移除 \(card.name)")
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .buttonStyle(.borderless)
                }
                .frame(height: CGFloat(min(cards.count, 6) * 27))
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("添加文件…") { importing = true }.disabled(cards.count >= EReaderCard.capacity)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("按此顺序排队") {
                    guard let player else { return }
                    do {
                        try runtime.queueEReaderCards(cards, player: player)
                        dismiss()
                    } catch { errorMessage = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(cards.isEmpty || player == nil)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 455)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            do {
                let files = try result.get().sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                guard files.count <= EReaderCard.capacity - cards.count else {
                    throw StudioError("一次最多排入 \(EReaderCard.capacity) 条点码。")
                }
                cards += try files.map(EReaderCard.init(file:))
                errorMessage = nil
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

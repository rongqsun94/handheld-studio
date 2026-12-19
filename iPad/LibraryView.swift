import ROMCatalog
import SwiftUI

extension ROMPlatform {
    var iPadTitle: String {
        switch self {
        case .gb: "Game Boy"
        case .gbc: "Game Boy Color"
        case .gba: "Game Boy Advance"
        case .nds: "Nintendo DS"
        case .threeDS: "Nintendo 3DS"
        case .switchConsole: "Nintendo Switch"
        }
    }

    var iPadSymbol: String {
        switch self {
        case .gb, .gbc: "rectangle.portrait"
        case .gba: "rectangle"
        case .nds, .threeDS: "rectangle.split.1x2"
        case .switchConsole: "gamecontroller"
        }
    }
}

@MainActor
struct IPadLibraryView: View {
    @ObservedObject var library: IPadLibrary
    let play: (IPadGame) -> Void
    let pickFiles: () -> Void
    let openTransfer: () -> Void
    let importing: Bool
    private let columns = [GridItem(.adaptive(minimum: 236), spacing: 12)]
    private let platforms: [ROMPlatform] = [.gb, .gbc, .gba, .nds]

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if library.games.isEmpty {
                emptyLibrary
            } else {
                libraryGrid
            }
            if importing {
                ProgressView(String(localized: "ipad.library.importing", defaultValue: "正在导入游戏…", table: "RuntimeAlerts"))
                    .padding(14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label(String(localized: "ipad.library.empty", defaultValue: "游戏库为空", table: "RuntimeAlerts"),
                  systemImage: "gamecontroller")
        } description: {
            Text(String(localized: "ipad.library.emptyHint",
                        defaultValue: "导入 .gb、.gbc、.gba 或 .nds 游戏，App 会自动识别平台。", table: "RuntimeAlerts"))
        } actions: {
            ViewThatFits {
                HStack(spacing: 12) { importButtons }
                VStack(spacing: 12) { importButtons }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var importButtons: some View {
        Button(IPadRuntimeMessages.Labels.importFromFiles, systemImage: "folder", action: pickFiles)
            .buttonStyle(.borderedProminent)
            .disabled(importing)
        Button(IPadRuntimeMessages.Labels.lanUpload, systemImage: "wifi", action: openTransfer)
            .buttonStyle(.bordered)
    }

    private var libraryGrid: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(platforms, id: \.self) { platform in
                    let games = library.games.filter { $0.platform == platform }
                    if !games.isEmpty {
                        Section {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                                ForEach(games) { game in
                                    gameCard(game)
                                }
                            }
                        } header: {
                            Text(platform.iPadTitle)
                                .font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
            }
            .padding()
        }
    }

    private func gameCard(_ game: IPadGame) -> some View {
        Button {
            play(game)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: game.platform.iPadSymbol)
                    .font(.title3)
                    .foregroundStyle(IPadTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(IPadTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text(game.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                Spacer(minLength: 0)
                Image(systemName: "play.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
            .background(IPadTheme.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(IPadTheme.line) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(String(localized: "ipad.library.openGameHint", defaultValue: "打开游戏", table: "RuntimeAlerts"))
    }
}

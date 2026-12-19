import AppKit
import ModernPlatforms
import SwiftUI

@MainActor
struct LocalWirelessSheet: View {
    @ObservedObject var session: LocalWirelessSession
    let first: Game
    let games: [Game]
    let start: (Game, Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var otherID: Game.ID?
    @State private var starting = false
    @State private var useSelectedContent = true
    @State private var errorMessage: String?

    private var second: Game {
        games.first { $0.id == otherID } ?? games.first(where: { $0.id != first.id }) ?? first
    }

    private var canUseSelectedContent: Bool {
        switch session.console {
        case .threeDS:
            first.threeDSBaseTitleID != nil || second.threeDSBaseTitleID != nil
        case .switchConsole:
            first.edenWirelessSelection != nil || second.edenWirelessSelection != nil
        case .switchRyubing:
            first.canFollowRyubingWirelessContent || second.canFollowRyubingWirelessContent
        }
    }

    private var contentToggle: (label: String, help: String) {
        switch session.console {
        case .threeDS:
            ("沿用单人游戏的更新", "按各游戏的启动方式同步更新。替换前会备份联机目录中原有的更新。")
        case .switchConsole:
            ("沿用 Eden 的更新和 DLC", "使用游戏库里保存的 Eden 选择。两个联机窗口各用自己的系统资料。")
        case .switchRyubing:
            ("沿用 Ryubing 的更新和 DLC", "这次联机使用单人资料中的选择。两个窗口退出后恢复联机目录中原有的选择。")
        }
    }

    var body: some View {
        if let connection = session.connection {
            LocalRoomView(console: session.console, connection: connection, end: session.close)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(session.console.name) 本地无线联机").font(.title2.weight(.semibold))
                LabeledContent("玩家 1", value: first.title)
                Picker("玩家 2", selection: Binding(get: { second.id }, set: { otherID = $0 })) {
                    ForEach(games) { game in
                        Text(game.id == first.id ? "\(game.title)（同一游戏）" : game.title).tag(game.id)
                    }
                }
                .disabled(starting)
                Text("两个游戏分别在 \(session.console.engine.name) 窗口中运行。每位玩家使用单独的系统配置和游戏存档。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if session.console == .switchConsole {
                    Text("首次运行零售游戏，在两个 Eden 窗口分别导入系统资料。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if session.console == .switchRyubing {
                    Text("工作台会启动本机房间并配置两个窗口。进入游戏后，在两边分别选择本地通信。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if canUseSelectedContent {
                    Toggle(contentToggle.label, isOn: $useSelectedContent)
                        .help(contentToggle.help)
                        .disabled(starting)
                }
                if let errorMessage {
                    Text(errorMessage).font(.callout).foregroundStyle(.red)
                }
                HStack(spacing: 10) {
                    if starting { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(starting)
                    Button("启动两个窗口") {
                        let selected = second
                        let followsContent = canUseSelectedContent && useSelectedContent
                        starting = true
                        errorMessage = nil
                        Task { @MainActor in
                            defer { starting = false }
                            do { try await start(selected, followsContent) }
                            catch { errorMessage = RuntimeAlerts.message(for: error) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(starting)
                }
            }
            .padding(24)
            .frame(width: 470)
            .tint(StudioTheme.orange)
            .interactiveDismissDisabled(starting)
        }
    }
}

@MainActor
struct LocalRoomView: View {
    let console: LocalWirelessSession.Console
    let connection: LocalWirelessSession.Connection?
    let end: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(console.name) 本地房间").font(.title2.weight(.semibold))
            if let connection, console == .switchRyubing {
                Text("两个 Ryubing 窗口已配置为使用本机房间。请在游戏中选择本地通信。")
                    .fixedSize(horizontal: false, vertical: true)
                selectionLabels(connection)
                Text("关闭房间后，两个游戏窗口仍可用于保存进度。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let connection {
                credentials("地址", connection.host)
                credentials("端口", String(connection.port))
                credentials("密码", connection.password)
                selectionLabels(connection)
                if console == .threeDS {
                    Text("两个 Azahar 窗口需要不同的系统用户名，可在设置的 System → Username 修改。")
                } else {
                    Text("在两个 Eden 窗口的设置里打开 Network，选择活动网络接口并关闭飞行模式。连接时填写不同的昵称。")
                }
                Text("在各自窗口选择 Multiplayer → Direct Connect to Room，填入房间信息，再在游戏里选择本地通信。")
                if console == .switchConsole {
                    Text("如果游戏已打开，确认 Eden 的连接提示。首次更改网络设置后，如游戏无法发现对方，可在房间连接后重启游戏。")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("房间已关闭。")
            }
            HStack {
                Spacer()
                if connection != nil {
                    Button("关闭房间") {
                        end()
                        dismiss()
                    }
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 470)
    }

    @ViewBuilder
    private func selectionLabels(_ connection: LocalWirelessSession.Connection) -> some View {
        if console == .threeDS {
            ForEach(connection.threeDSUpdateSelections.indices, id: \.self) { index in
                if let selection = connection.threeDSUpdateSelections[index] {
                    let player = String(index + 1)
                    let title = String(localized: "runtime.wireless.threeDSUpdate.playerLabel",
                                       defaultValue: "玩家 \(player)", table: "RuntimeAlerts")
                    LabeledContent(title, value: RuntimeAlerts.wirelessThreeDSUpdateLabel(selection))
                }
            }
        } else {
            ForEach(connection.switchContentSelections.indices, id: \.self) { index in
                if let selection = connection.switchContentSelections[index] {
                    let player = String(index + 1)
                    let title = String(localized: "runtime.wireless.content.playerSelection",
                                       defaultValue: "玩家 \(player) 已选", table: "RuntimeAlerts")
                    LabeledContent(title, value: RuntimeAlerts.wirelessSwitchContentLabel(selection))
                }
            }
        }
    }

    private func credentials(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospaced().textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            } label: {
                Image(systemName: "document.on.document")
            }
            .accessibilityLabel("复制\(label)")
        }
    }
}

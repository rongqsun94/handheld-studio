import ModernPlatforms
import ROMCatalog
import SwiftUI

struct SwitchFileInspectionSheet: View {
    let game: Game
    let application: URL?
    let ryubingHomebrewProfile: URL
    @Environment(\.dismiss) private var dismiss
    @State private var result: SwitchContainerInspection?
    @State private var identity: SwitchGameIdentification?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("检查 Switch 游戏文件").font(.title2.weight(.semibold))
            Text(game.url.lastPathComponent).textSelection(.enabled).foregroundStyle(.secondary)
            if let result {
                let issue = result.issue
                Label(issue.map(message) ?? (result.format == .xci ? "卡带分区表可读" : "安装包文件表可读"),
                      systemImage: issue == nil ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(issue == nil ? Color.green : StudioTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 23, verticalSpacing: 8) {
                    if let count = result.entryCount {
                        GridRow {
                            Text(result.format == .xci ? "secure 分区文件" : "安装包文件")
                            Text(count, format: .number).monospacedDigit()
                        }
                    }
                    if let count = result.contentArchiveCount, result.hasStandaloneProgram != true {
                        GridRow {
                            Text("NCA 文件")
                            Text(count, format: .number).monospacedDigit()
                        }
                    }
                }
                if result.hasCardInitialData == true {
                    Text("此镜像保留了卡带起始数据。").foregroundStyle(.secondary)
                }
                if issue == nil, result.hasNormalPartition == false, game.switchEngine == .eden {
                    Text("Eden 还需要卡带包含 normal 分区。").foregroundStyle(StudioTheme.orange)
                }
                Text("游戏内容由 \(game.switchEngine.name) 读取并启动。")
                    .foregroundStyle(.secondary)
            } else if identity == nil {
                ProgressView("正在读取文件表…").controlSize(.small)
            }
            if let identity {
                if let titleID = identity.titleID {
                    LabeledContent(identity.status == .baseGame ? "本体 Title ID" : "程序 Title ID") {
                        Text(titleID).monospaced().textSelection(.enabled)
                            .accessibilityLabel("Title ID \(titleID)")
                    }
                }
                if let note = identityMessage(identity.status) {
                    Text(note).foregroundStyle(StudioTheme.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 420)
        .task {
            let url = game.url
            let profile = application.flatMap {
                SwitchSystemProfile(engine: game.switchEngine, application: $0, game: url,
                                    ryubingHomebrewProfile: ryubingHomebrewProfile)
            }
            async let lookup = SwitchTitleID.inspect(url, keys: profile?.keys)
            let container = await Task.detached(priority: .userInitiated) { SwitchContainerInspection.inspect(url) }.value
            let identified = await lookup
            guard !Task.isCancelled else { return }
            result = container
            identity = identified
        }
    }

    private func identityMessage(_ status: SwitchGameIdentification.Status) -> String? {
        switch status {
        case .baseGame, .standaloneProgram, .unsupported: nil
        case .programOnly: "已读取程序编号。本体包身份待核对。"
        case .missingHeaderKey: "配置所选模拟器的 NCA 头部密钥后，可读取本体编号。"
        case .unreadable: "无法读取程序编号。请检查备份和模拟器系统资料。"
        case .noBaseGame: "未找到本体程序。更新和追加内容需要搭配游戏本体使用。"
        case .ambiguous: "包内包含多个作品的程序。请选择单独的游戏备份。"
        }
    }

    private func message(for issue: SwitchContainerInspection.Issue) -> String {
        switch issue {
        case .invalidHeader: "无法识别游戏文件头。"
        case .truncated: "文件长度不足。请检查备份是否完整。"
        case .invalidFileTable: "文件表损坏或格式异常。"
        case .tableTooLarge: "文件表超过本地检查范围。"
        case .missingSecurePartition: "找不到卡带的 secure 分区。"
        case .emptyContent: "游戏文件中没有可列出的内容。"
        case .unreadable: "无法读取游戏文件。"
        }
    }
}

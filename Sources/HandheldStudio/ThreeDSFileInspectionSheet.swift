import ROMCatalog
import SwiftUI

struct ThreeDSFileInspectionSheet: View {
    let game: Game
    @Environment(\.dismiss) private var dismiss
    @State private var inspection: ThreeDSGameInspection?
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("检查 3DS 游戏文件").font(.title2.weight(.semibold))
            Text(game.url.lastPathComponent).foregroundStyle(StudioTheme.secondary).textSelection(.enabled)
            if let inspection {
                Label(message(inspection), systemImage: inspection.status == .clearExecutable
                      ? "checkmark.circle" : "info.circle")
                    .foregroundStyle(inspection.status == .clearExecutable ? Color.green : StudioTheme.orange)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("文件类型", value: formatName(inspection.format))
                if inspection.isCompressed == true { LabeledContent("压缩格式", value: "Z3DS") }
                if let titleID = inspection.titleID {
                    LabeledContent("Title ID") {
                        Text(titleID).monospaced().textSelection(.enabled)
                            .accessibilityLabel("Title ID \(titleID)")
                    }
                }
                if let productCode = inspection.productCode {
                    LabeledContent("产品编号") { Text(productCode).monospaced().textSelection(.enabled) }
                }
                if let titleVersion = inspection.titleVersion {
                    LabeledContent("标题版本") { Text(titleVersion, format: .number.grouping(.never)).monospacedDigit() }
                }
                if let revision = inspection.revision {
                    LabeledContent("程序修订号") { Text(revision, format: .number.grouping(.never)).monospacedDigit() }
                }
            } else if finished, let installed = game.threeDSInstalledApplication {
                Label("已安装到内置 Azahar。", systemImage: "checkmark.circle").foregroundStyle(Color.green)
                LabeledContent("Title ID", value: String(format: "%016llX", installed.titleID))
            } else if finished {
                Text("无法识别 3DS 文件格式。").foregroundStyle(StudioTheme.secondary)
            } else {
                ProgressView("正在检查文件头…").controlSize(.small)
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 440)
        .task {
            let url = game.url
            let result = await Task.detached(priority: .userInitiated) { ThreeDSGameInspection.inspect(url) }.value
            guard !Task.isCancelled else { return }
            inspection = result
            finished = true
        }
    }

    private func message(_ inspection: ThreeDSGameInspection) -> String {
        switch inspection.status {
        case .clearExecutable: "检测到未加密的可执行游戏。"
        case .encryptedExecutable: "检测到加密游戏。当前内置 Azahar 需要已解密的游戏备份。"
        case .nonExecutable: "此文件缺少可执行的游戏内容。"
        case .installableApplication:
            if inspection.isEncrypted == true {
                "检测到加密 CIA。请使用已完整解密的本体备份。"
            } else if game.threeDSInstalledApplication != nil {
                "已安装到内置 Azahar。"
            } else {
                "从游戏库启动时，内置 Azahar 会安装这个 CIA。"
            }
        case .updateOrAddOn: "此文件是更新或追加内容。请先导入对应的游戏本体。"
        case .invalid: "文件不完整或容器格式无效。"
        case .managedByEngine: "启动时由 Azahar 检查此文件。"
        }
    }

    private func formatName(_ format: ThreeDSGameInspection.Format) -> String {
        switch format {
        case .ncch: "NCCH"
        case .ncsd: "NCSD"
        case .cia: "CIA"
        case .homebrew: "3DSX"
        case .engineManaged: game.url.pathExtension.uppercased()
        case .unknown: "未知"
        }
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct GameBoyPrinterView: View {
    @ObservedObject var runtime: Runtime
    @Environment(\.dismiss) private var dismiss
    @State private var selection: GameBoyPrint.ID?
    @State private var errorMessage: String?

    private var pageIndex: Int? {
        runtime.gameBoyPrints.firstIndex { $0.id == selection } ?? runtime.gameBoyPrints.indices.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("GB 打印机", systemImage: "printer")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text(runtime.gameBoyPrinterConnected ? "已连接" : "已断开")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let pageIndex {
                let page = runtime.gameBoyPrints[pageIndex]
                preview(page.image)
                navigation(for: pageIndex)
            } else {
                VStack(spacing: 8) {
                    Text("暂无打印内容").font(.headline)
                    if runtime.gameBoyPrinterConnected {
                        Text("在游戏中选择打印。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存 PNG…") {
                    if let pageIndex { export(runtime.gameBoyPrints[pageIndex], number: pageIndex + 1) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pageIndex == nil)
            }
        }
        .padding(22)
        .frame(width: 500, height: 440)
        .tint(StudioTheme.orange)
    }

    private func preview(_ image: CGImage) -> some View {
        ScrollView {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: CGFloat(image.width) * 2, height: CGFloat(image.height) * 2)
                .accessibilityLabel("打印图像")
                .padding(16)
                .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity)
        .background(StudioTheme.background, in: RoundedRectangle(cornerRadius: 9))
    }

    private func navigation(for index: Int) -> some View {
        HStack(spacing: 10) {
            if runtime.gameBoyPrints.count > 1 {
                Button {
                    selection = runtime.gameBoyPrints[index - 1].id
                    errorMessage = nil
                } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("上一张")
                    .disabled(index == 0)
            }
            Text("第 \(index + 1) 张，共 \(runtime.gameBoyPrints.count) 张")
                .monospacedDigit()
                .font(.callout)
                .foregroundStyle(.secondary)
            if runtime.gameBoyPrints.count > 1 {
                Button {
                    selection = runtime.gameBoyPrints[index + 1].id
                    errorMessage = nil
                } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("下一张")
                    .disabled(index + 1 == runtime.gameBoyPrints.count)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func export(_ page: GameBoyPrint, number: Int) {
        let panel = NSSavePanel()
        panel.title = "保存打印图像"
        panel.prompt = "保存"
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Game Boy Print \(number).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try runtime.exportGameBoyPrint(page, to: url)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

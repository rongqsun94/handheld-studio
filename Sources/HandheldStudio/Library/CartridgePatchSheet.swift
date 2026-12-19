import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct CartridgePatchSheet: View {
    let game: Game
    let apply: (URL, CartridgePatchChecksum?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var patch: URL?
    @State private var checksum = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("应用卡带补丁").font(.title2.weight(.semibold))
            LabeledContent("底本游戏", value: game.title)
            HStack {
                if let patch { Text(patch.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                Button(patch == nil ? "选择补丁…" : "更换补丁…", action: choosePatch)
                    .disabled(working)
            }
            TextField("底本校验值", text: $checksum, prompt: Text("十六进制校验值（可选）"))
                .accessibilityLabel("底本校验值")
                .font(.system(.callout, design: .monospaced))
                .disabled(working)
            Text("可填补丁作者提供的 CRC32、MD5、SHA-1 或 SHA-256。IPS 和 IPS32 记录改动位置，底本版本需用发布者的校验值核对。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let message {
                Text(message).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("应用补丁", action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || patch == nil)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 515)
        .tint(StudioTheme.orange)
        .interactiveDismissDisabled(working)
    }

    private func choosePatch() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.data, .item]
        panel.directoryURL = patch?.deletingLastPathComponent() ?? game.url.deletingLastPathComponent()
        panel.message = "选择卡带补丁文件"
        let finished: (NSApplication.ModalResponse) -> Void = { result in
            guard result == .OK, let selected = panel.url else { return }
            patch = selected
            message = nil
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finished)
        } else {
            panel.begin(completionHandler: finished)
        }
    }

    private func submit() {
        guard let patch, !working else { return }
        message = nil
        do {
            let expected = try CartridgePatchChecksum.parse(checksum)
            working = true
            Task { @MainActor in
                defer { working = false }
                do {
                    try await apply(patch, expected)
                    dismiss()
                } catch {
                    if !Task.isCancelled { message = RuntimeAlerts.message(for: error) }
                }
            }
        } catch {
            message = RuntimeAlerts.message(for: error)
        }
    }
}

struct CartridgePatchInfoSheet: View {
    let title: String
    let receipt: CartridgePatchReceipt
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("补丁信息").font(.title2.weight(.semibold))
            Text(title).foregroundStyle(.secondary)
            LabeledContent("补丁格式", value: receipt.format)
            if let expected = receipt.expectedBase {
                digest("已核对底本 \(expected.algorithm.label)", value: expected.value)
            }
            Divider()
            digest("底本 SHA-256 · \(receipt.baseName)", value: receipt.baseSHA256)
            digest("补丁 SHA-256 · \(receipt.patchName)", value: receipt.patchSHA256)
            digest("输出 SHA-256", value: receipt.resultSHA256)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 550)
    }

    private func digest(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
    }
}

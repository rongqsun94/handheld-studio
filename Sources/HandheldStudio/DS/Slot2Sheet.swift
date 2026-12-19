import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct Slot2Sheet: View {
    let game: Game
    let gbaGames: [Game]
    let dataPaths: StudioPaths
    let attach: (URL, URL?, Game?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rom: URL?
    @State private var save: URL?
    @State private var managedSource: Game?
    @State private var errorMessage: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("插入 GBA 卡带").font(.title2.weight(.semibold))
            Text(game.title).font(.callout).foregroundStyle(.secondary)
            PickerRow(title: "GBA 卡带", url: rom, choose: {
                if let chosen = pick(["gba"], prompt: "选择 GBA 卡带") {
                    rom = chosen
                    save = nil
                    managedSource = nil
                }
            }, clear: nil)
            if !gbaGames.isEmpty {
                Menu("从游戏库选择") {
                    ForEach(gbaGames) { source in
                        Button(source.title) {
                            rom = source.url
                            let candidate = dataPaths.classicBatteryURL(source)
                            save = FileManager.default.isReadableFile(atPath: candidate.path) ? candidate : nil
                            managedSource = save == nil ? nil : source
                        }
                    }
                }
                .fixedSize()
            }
            PickerRow(title: "GBA 存档（可选）", url: save, choose: {
                if let chosen = pick(["sav", "srm"], prompt: "选择 GBA 存档") {
                    save = chosen
                    managedSource = nil
                }
            }, clear: save == nil ? nil : {
                save = nil
                managedSource = nil
            })
            Text(managedSource == nil
                 ? "带存档运行时，GBA 游戏进度会写入副本。退出 DS 游戏后，可从游戏卡片菜单导出。"
                 : "双卡模式会为 DS 和 GBA 分别创建存档副本。两个进度保存后，可在「管理双卡迁移存档」中一起采用。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("插入", action: insert)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(rom == nil)
            }
        }
        .padding(24)
        .frame(width: 455)
        .tint(StudioTheme.orange)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private func insert() {
        guard let rom, !busy else { return }
        let save = save
        let source = managedSource
        errorMessage = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await attach(rom, save, source)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = RuntimeAlerts.message(for: error)
            }
        }
    }

    private func pick(_ extensions: [String], prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.message = prompt
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

private struct PickerRow: View {
    let title: String
    let url: URL?
    let choose: () -> Void
    let clear: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.callout.weight(.medium))
                if let url { Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if let clear {
                Button(action: clear) { Image(systemName: "xmark.circle") }
                    .accessibilityLabel("移除选中的文件")
            }
            Button(url == nil ? "选择…" : "更换…", action: choose)
        }
    }
}

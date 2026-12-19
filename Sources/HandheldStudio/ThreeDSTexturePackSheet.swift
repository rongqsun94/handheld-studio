import AppKit
import SwiftUI

@MainActor
struct ThreeDSTexturePackSheet: View {
    let game: Game
    let pack: ThreeDSTexturePack
    let setEnabled: (Bool) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var enabled: Bool
    @State private var installedDirectory: URL?
    @State private var busy = false
    @State private var confirmingRemoval = false
    @State private var error: String?

    init(game: Game, pack: ThreeDSTexturePack, setEnabled: @escaping (Bool) throws -> Void) {
        self.game = game
        self.pack = pack
        self.setEnabled = setEnabled
        _enabled = State(initialValue: game.threeDSTexturePackEnabled)
        _installedDirectory = State(initialValue: pack.installedDirectory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("3DS 材质包").font(.title2.weight(.semibold))
                Text(game.title).foregroundStyle(StudioTheme.secondary)
            }
            LabeledContent("Title ID") {
                Text(pack.titleID).font(.body.monospaced()).textSelection(.enabled)
            }
            if let installedDirectory {
                Toggle("启用材质包", isOn: Binding(get: { enabled }, set: { updateEnabled($0) }))
                    .disabled(busy)
                HStack {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([installedDirectory])
                    }
                    Button("移除材质包…", role: .destructive) { confirmingRemoval = true }
                }
                .disabled(busy)
            } else {
                Text("尚未导入材质包").foregroundStyle(StudioTheme.secondary)
            }
            Text("选择包含 PNG、DDS 或 KTX 材质的文件夹。启用后，下次使用内置模拟器启动游戏时生效。")
                .foregroundStyle(StudioTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small).accessibilityLabel("正在更新材质包") }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button(installedDirectory == nil ? "导入材质包文件夹…" : "更换材质包…", action: chooseFolder)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 500)
        .interactiveDismissDisabled(busy)
        .confirmationDialog("移除已导入的材质包？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) { perform { try $0.remove() } }
        } message: {
            Text("将删除游戏库中的材质包副本。")
        }
    }

    private func updateEnabled(_ value: Bool) {
        do {
            try setEnabled(value)
            enabled = value
            error = nil
        } catch {
            self.error = RuntimeAlerts.message(for: error)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择 3DS 材质包文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "导入"
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            perform { try $0.install(from: folder) }
        }
    }

    private func perform(_ operation: @escaping @Sendable (ThreeDSTexturePack) throws -> Void) {
        busy = true
        error = nil
        Task {
            defer {
                installedDirectory = pack.installedDirectory
                busy = false
            }
            do {
                let pack = self.pack
                try await Task.detached(priority: .userInitiated) { try operation(pack) }.value
            } catch {
                self.error = RuntimeAlerts.message(for: error)
            }
        }
    }
}

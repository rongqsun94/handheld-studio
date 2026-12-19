import AppKit
import ROMCatalog
import SwiftUI

@MainActor
struct DSiModeSheet: View {
    let game: Game
    let profile: DSiGameProfile
    let cartridge: DSiCartridge
    let launch: (_ bootingGame: Bool) async throws -> Void
    let adopt: () async throws -> URL?

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failed = false
    @State private var message: String?
    @State private var backup: URL?
    @State private var foundDSSave = false
    @State private var foundDSiSave = false

    var body: some View {
        let application = DSiCompanion.application()
        let companionAvailable = (try? application.get()) != nil
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Nintendo DSi 模式").font(.title2.weight(.semibold))
                Text(game.title).foregroundStyle(.secondary)
            }

            if cartridge.hasDSiProgram {
                Text(cartridge.mode == .enhanced ? "此卡带包含 DS 和 DSi 程序。" : "此卡带包含 DSi 专用程序。")
                LabeledContent("DS 游戏内存档", value: foundDSSave ? "已找到" : "尚无存档")
                LabeledContent("DSi 游戏内存档", value: foundDSiSave ? "已找到" : "尚无存档")
                Text("首次启动可沿用已有的 DS 游戏内存档。以后分别保存进度，可把 DSi 进度带回 DS。")
                    .foregroundStyle(.secondary)
                HStack {
                    Text("在独立窗口的 Config 菜单配置相机、麦克风和 DSi 系统资料。")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("打开设置…") { openCompanion(bootingGame: false) }
                        .disabled(busy || !companionAvailable)
                }
                if case .failure(let issue) = application {
                    Text(RuntimeAlerts.message(for: issue)).foregroundStyle(.secondary)
                }
            } else {
                Text(RuntimeAlerts.dsiIncompleteCartridgeNote).foregroundStyle(.red)
            }

            if let message { Text(message).foregroundStyle(failed ? Color.red : Color.primary) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if let backup {
                    Button("显示 DS 备份") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                }
                if cartridge.hasDSiProgram && foundDSiSave {
                    Button("采用 DSi 存档", action: adoptSave)
                        .disabled(busy)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("在 DSi 模式打开") { openCompanion(bootingGame: true) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !companionAvailable || !cartridge.hasDSiProgram)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(busy)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        foundDSSave = profile.hasDSSave
        foundDSiSave = profile.hasDSiSave
    }

    private func openCompanion(bootingGame: Bool) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                try await launch(bootingGame)
                dismiss()
            } catch is CancellationError {
                return
            } catch { showError(error) }
        }
    }

    private func adoptSave() {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                backup = try await adopt()
                failed = false
                message = backup == nil ? "DS 游戏内进度已就绪。" : "已采用 DSi 进度，并备份原 DS 存档。"
                refresh()
            } catch is CancellationError {
                return
            } catch { showError(error) }
        }
    }

    private func showError(_ error: Error) {
        message = RuntimeAlerts.message(for: error)
        failed = true
    }
}

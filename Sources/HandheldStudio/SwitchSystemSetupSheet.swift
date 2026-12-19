import AppKit
import ModernPlatforms
import SwiftUI

@MainActor
struct SwitchSystemSetupSheet: View {
    let override: (ModernEngine) -> URL?
    @Environment(\.dismiss) private var dismiss
    @State private var engine: ModernEngine
    @State private var profile: SwitchSystemProfile?
    @State private var keys = SwitchSystemProfile.Finding.missing
    @State private var firmware = SwitchSystemProfile.Finding.missing
    @State private var error: String?
    @State private var opening = false

    init(initialEngine: ModernEngine, override: @escaping (ModernEngine) -> URL?) {
        self.override = override
        _engine = State(initialValue: initialEngine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Switch 系统资料").font(.title2.weight(.semibold))
            Picker("模拟器", selection: $engine) {
                ForEach(ModernEngine.switchEngines, id: \.self) { Text($0.name).tag($0) }
            }
            if let profile {
                Text(profile.directory.path).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 21, verticalSpacing: 8) {
                    GridRow { Text("prod.keys").monospaced(); finding(keys, folder: false) }
                    GridRow { Text("已注册的固件内容"); finding(firmware, folder: true) }
                }
                .font(.callout)
                Text("目录检查只显示文件情况。固件版本、解密和游戏启动由所选模拟器验证。")
                    .font(.callout).foregroundStyle(StudioTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("请先在侧栏选择 \(engine.name) 应用。")
                    .font(.callout).foregroundStyle(StudioTheme.secondary)
            }
            if let error { Text(error).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let profile, FileManager.default.fileExists(atPath: profile.directory.path) {
                    Button("显示资料目录") { NSWorkspace.shared.open(profile.directory) }
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("打开 \(engine.name)", action: openEngine)
                    .buttonStyle(.borderedProminent)
                    .disabled(opening || profile == nil)
            }
        }
        .padding(24)
        .frame(width: 455)
        .onAppear { refresh() }
        .onChange(of: engine) { _, _ in
            error = nil
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func finding(_ status: SwitchSystemProfile.Finding, folder: Bool) -> some View {
        let text = switch status {
        case .found: folder ? "发现内容文件" : "已找到"
        case .missing: "未找到"
        case .empty: folder ? "暂无内容文件" : "文件为空"
        case .unreadable: "无法读取"
        }
        return Label(text, systemImage: status == .found ? "checkmark.circle" : "exclamationmark.circle")
            .foregroundStyle(status == .found ? Color.green : StudioTheme.secondary)
    }

    private func refresh() {
        profile = ModernLauncher.installedApplication(for: engine, override: override(engine))
            .flatMap { SwitchSystemProfile(engine: engine, application: $0) }
        keys = profile?.keyFinding ?? .missing
        firmware = profile?.firmwareFinding ?? .missing
    }

    private func openEngine() {
        let selected = engine
        let application = override(selected)
        error = nil
        opening = true
        Task {
            defer { opening = false; refresh() }
            do { try await ModernLauncher.openSwitchSettings(for: selected, using: application) }
            catch { self.error = RuntimeAlerts.message(for: error) }
        }
    }
}

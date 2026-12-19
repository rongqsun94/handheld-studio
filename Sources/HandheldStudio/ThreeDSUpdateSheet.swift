import AppKit
import ModernPlatforms
import ROMCatalog
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ThreeDSUpdateSheet: View {
    private enum Profile: CaseIterable, Identifiable {
        case builtIn, compatibility, standalone, directory

        var id: Self { self }
        var label: String {
            switch self {
            case .builtIn: "内置 Azahar"
            case .compatibility: "Azahar \(AzaharCompatibility.version)"
            case .standalone: "独立 Azahar"
            case .directory: "自选 SD 卡目录"
            }
        }
    }

    let game: Game
    let titleID: UInt64
    let paths: StudioPaths
    let application: URL?
    let builtInIsRunning: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var profile: Profile
    @State private var externalCard: URL?
    @State private var selectedCard: URL?
    @State private var store: ThreeDSUpdateStore?
    @State private var status: ThreeDSUpdateStore.Status?
    @State private var busy = false
    @State private var successful = false
    @State private var notice: String?

    init(game: Game, titleID: UInt64, paths: StudioPaths, application: URL?,
         builtInIsRunning: @escaping () -> Bool) {
        self.game = game
        self.titleID = titleID
        self.paths = paths
        self.application = application
        self.builtInIsRunning = builtInIsRunning
        switch game.threeDSLaunchMode {
        case .automatic: _profile = State(initialValue: .builtIn)
        case .compatibility: _profile = State(initialValue: .compatibility)
        case .standalone: _profile = State(initialValue: .standalone)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("管理 3DS 游戏更新").font(.title2.weight(.semibold))
                Text(game.title).font(.headline)
                Text(String(format: "%016llX", titleID))
                    .font(.caption.monospaced()).foregroundStyle(StudioTheme.secondary)
            }
            Picker("安装位置", selection: $profile) {
                ForEach(Profile.allCases) { Text($0.label).tag($0) }
            }
            .disabled(busy)
            if profile == .directory {
                Button("选择 SD 卡目录…", action: selectSDCard).disabled(busy)
            }
            if let selectedCard {
                Text(selectedCard.path).font(.caption).lineLimit(1)
                    .truncationMode(.middle).textSelection(.enabled).foregroundStyle(StudioTheme.secondary)
                    .help(selectedCard.path)
            }

            if let status {
                LabeledContent("当前启动版本") {
                    Text(status.active.map(packageLabel) ?? "游戏本体").fontWeight(.medium)
                }
                let earlier = status.available.filter { $0.fingerprint == nil || $0.fingerprint != status.active?.fingerprint }
                if !earlier.isEmpty {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(earlier, id: \.id) { version in
                                HStack {
                                    Text(packageLabel(version))
                                    Spacer()
                                    Button("启用") { change("已启用所选更新。") { try $0.activate(version) } }
                                        .accessibilityLabel("启用 \(packageLabel(version))")
                                }
                                .padding(.horizontal, 10).padding(.vertical, 5)
                            }
                        }
                    }
                    .frame(height: min(144, CGFloat(earlier.count) * 35))
                    .background(StudioTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                    .disabled(busy)
                }
            }

            Text("退出游戏和 Azahar 后，可以导入已解密的更新 CIA 或 ZCIA。替换或停用前会备份当前更新。")
                .foregroundStyle(StudioTheme.secondary).fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice).foregroundStyle(successful ? .primary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if status?.hasActiveContent == true {
                    Button("切回本体") { change("已停用更新。下次启动会运行本体。") { try $0.disable() } }
                        .disabled(busy)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("安装更新…", action: install).buttonStyle(.borderedProminent)
                    .disabled(store == nil || status == nil || busy)
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 565)
        .interactiveDismissDisabled(busy)
        .onAppear(perform: refresh)
        .onChange(of: profile) { _, _ in refresh() }
    }

    private func card() throws -> URL? {
        switch profile {
        case .builtIn: return paths.azaharBuiltInSDCard(for: game)
        case .compatibility: return try AzaharSDCard.compatibility(profile: paths.azaharCompatibilityProfile)
        case .standalone:
            guard let application = ModernLauncher.installedApplication(for: .azahar, override: application) else {
                throw ModernLaunchError.emulatorNotFound(.azahar)
            }
            return try AzaharSDCard.standalone(application: application)
        case .directory:
            return try externalCard.map(AzaharSDCard.validateSelection)
        }
    }

    private func packageLabel(_ version: ThreeDSUpdateStore.Version) -> String {
        guard let number = version.version else {
            if version.source == .backup {
                return String(localized: "runtime.threeDSUpdateStore.unknownBackupVersion",
                              defaultValue: "未识别版本的备份", table: "RuntimeAlerts")
            }
            return String(localized: "runtime.threeDSUpdateStore.installedVersion",
                          defaultValue: "已安装更新", table: "RuntimeAlerts")
        }
        let release = "\(number >> 10).\((number >> 4) & 63).\(number & 15)"
        let tmd = String(number)
        return String(localized: "runtime.threeDSUpdateStore.packageVersion",
                      defaultValue: "包版本 \(release)（TMD \(tmd)）", table: "RuntimeAlerts")
    }

    private func refresh() {
        selectedCard = nil
        store = nil
        status = nil
        notice = nil
        do {
            guard let selected = try card() else { return }
            let location = ThreeDSUpdateStore(sdCard: selected, baseTitleID: titleID)
            selectedCard = selected
            store = location
            let external = profile == .directory ? externalCard : nil
            busy = true
            Task {
                defer { busy = false }
                do {
                    let token = external?.startAccessingSecurityScopedResource() ?? false
                    defer { if token { external?.stopAccessingSecurityScopedResource() } }
                    status = try await Task.detached { try location.status() }.value
                }
                catch { report(error) }
            }
        } catch { report(error) }
    }

    private func selectSDCard() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 Azahar 的 SD 卡目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = externalCard
        busy = true
        let result = panel.runModal()
        busy = false
        guard result == .OK, let url = panel.url else { return }
        externalCard = url
        refresh()
    }

    private func install() {
        guard !busy, checkStopped() else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 3DS 更新包"
        panel.allowedContentTypes = ThreeDSFile.packageExtensions.sorted().map { UTType(filenameExtension: $0) ?? .data }
        panel.directoryURL = game.url.deletingLastPathComponent()
        busy = true
        let result = panel.runModal()
        busy = false
        guard result == .OK, let file = panel.url else { return }
        let id = titleID
        change("更新已安装。下次启动时生效。") { store in
            let token = file.startAccessingSecurityScopedResource()
            defer { if token { file.stopAccessingSecurityScopedResource() } }
            return try store.install(ThreeDSUpdateArchive.inspect(file, baseTitleID: id))
        }
    }

    private func change(_ message: String,
                        action: @escaping @Sendable (ThreeDSUpdateStore) throws -> ThreeDSUpdateStore.Status) {
        guard let store, !busy, checkStopped() else { return }
        let external = profile == .directory ? externalCard : nil
        notice = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                let token = external?.startAccessingSecurityScopedResource() ?? false
                defer { if token { external?.stopAccessingSecurityScopedResource() } }
                status = try await ModernLauncher.withAzaharClosed(using: application) { try action(store) }
                successful = true
                notice = message
            } catch { report(error) }
        }
    }

    private func checkStopped() -> Bool {
        guard !builtInIsRunning(), !ModernLauncher.azaharIsRunning(using: application) else {
            report(ModernLaunchError.azaharUpdateEngineRunning)
            return false
        }
        return true
    }

    private func report(_ error: Error) {
        successful = false
        notice = RuntimeAlerts.message(for: error)
    }
}

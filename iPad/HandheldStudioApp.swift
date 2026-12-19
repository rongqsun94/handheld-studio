import SwiftUI
import UniformTypeIdentifiers

private typealias Labels = IPadRuntimeMessages.Labels

enum IPadTheme {
    static let background = Color(red: 0.067, green: 0.074, blue: 0.086)
    static let panel = Color(red: 0.102, green: 0.113, blue: 0.128)
    static let line = Color.white.opacity(0.10)
    static let accent = Color(red: 1, green: 0.69, blue: 0.45)
}

@main
@MainActor
struct HandheldStudioIPadApp: App {
    var body: some Scene {
        WindowGroup {
            IPadStudioView()
                .preferredColorScheme(.dark)
                .tint(IPadTheme.accent)
        }
    }
}

@MainActor
private struct IPadStudioView: View {
    @StateObject private var library: IPadLibrary
    @StateObject private var runtime = IPadRuntime()
    @StateObject private var upload: LANUploadModel
    @Environment(\.scenePhase) private var phase
    @AppStorage("didReadIPadGuide") private var didReadGuide = false
    @State private var showingGuide = false
    @State private var showingTransfer = false
    @State private var showingFiles = false
    @State private var showingDSSetup = false
    @State private var importing = false
    @State private var error: String?

    init() {
        let library = IPadLibrary()
        _library = StateObject(wrappedValue: library)
        _upload = StateObject(wrappedValue: LANUploadModel(library: library))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let game = runtime.game {
                    IPadPlayerView(runtime: runtime, game: game)
                } else {
                    IPadLibraryView(library: library, play: play, pickFiles: openFilePicker,
                                    openTransfer: { showingTransfer = true }, importing: importing)
                        .disabled(runtime.isTransitioning)
                        .overlay {
                            if runtime.isTransitioning { ProgressView(Labels.startingGame) }
                        }
                        .navigationTitle("Handheld Studio")
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button(String(localized: "ipad.library.import", defaultValue: "导入", table: "RuntimeAlerts"),
                                       systemImage: "plus", action: openFilePicker)
                                    .disabled(importing)
                                Button(Labels.lanUpload, systemImage: "wifi") { showingTransfer = true }
                                    .accessibilityIdentifier("openLANUpload")
                                Menu(String(localized: "ipad.library.settings", defaultValue: "设置", table: "RuntimeAlerts"),
                                     systemImage: "ellipsis.circle") {
                                    Button(Labels.dsSystemFiles, systemImage: "gearshape") { showingDSSetup = true }
                                    Button(Labels.guide, systemImage: "questionmark.circle") { showingGuide = true }
                                }
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IPadTheme.background)
        }
        .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                Task { await importGames(urls) }
            case .failure(let failure):
                error = IPadRuntimeMessages.importFailure(failure)
            }
        }
        .sheet(isPresented: $showingGuide, onDismiss: { didReadGuide = true }) {
            guide
        }
        .sheet(isPresented: $showingTransfer, onDismiss: upload.stop) {
            LANUploadView(model: upload)
        }
        .sheet(isPresented: $showingDSSetup) {
            IPadDSSetupView(library: library)
        }
        .alert("Handheld Studio", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { dismissAlert() } }
        )) {
            Button(Labels.okay, role: .cancel, action: dismissAlert)
        } message: {
            Text(alertMessage ?? "")
        }
        .onChange(of: runtime.saveError) { _, message in
            if let message, !runtime.isTransitioning, runtime.closeError == nil { error = message }
        }
        .onChange(of: phase) { _, phase in
            if phase == .active {
                runtime.refreshKeyboardConnection()
            } else {
                runtime.pause()
            }
            if phase == .background {
                upload.stop()
                runtime.checkpointInBackground()
            }
        }
        .onAppear { showingGuide = !didReadGuide }
    }

    private var alertMessage: String? {
        runtime.closeError ?? error
    }

    private func dismissAlert() {
        error = nil
        runtime.dismissCloseError()
    }

    private var guide: some View {
        NavigationStack {
            List {
                guideRow(String(localized: "ipad.guide.importTitle", defaultValue: "导入游戏", table: "RuntimeAlerts"),
                         icon: "folder",
                         detail: String(localized: "ipad.guide.importDetail",
                                        defaultValue: "点「导入」从「文件」选择 .gb、.gbc、.gba 或 .nds。App 会识别平台并归入游戏库。",
                                        table: "RuntimeAlerts"))
                guideRow(String(localized: "ipad.guide.uploadTitle", defaultValue: "从同一网络上传", table: "RuntimeAlerts"),
                         icon: "wifi",
                         detail: String(localized: "ipad.guide.uploadDetail",
                                        defaultValue: "打开「局域网上传」。在同一 Wi‑Fi 的电脑或手机浏览器打开显示的网址，选择游戏并上传。",
                                        table: "RuntimeAlerts"))
                guideRow(String(localized: "ipad.guide.controlsTitle", defaultValue: "操作与存档", table: "RuntimeAlerts"),
                         icon: "gamecontroller",
                         detail: String(localized: "ipad.guide.controlsDetail",
                                        defaultValue: "横竖屏均可游玩。连接实体键盘后会自动隐藏虚拟按键，也可在游玩菜单切换。用方向键移动，X／Z 对应 A／B，回车开始。DS 下屏可直接触摸，游玩菜单支持即时存读档。",
                                        table: "RuntimeAlerts"))
                guideRow(Labels.dsSystemFiles, icon: "gearshape",
                         detail: String(localized: "ipad.guide.dsFilesDetail",
                                        defaultValue: "如果游戏需要主机系统文件，打开设置菜单里的「DS 系统资料」导入。",
                                        table: "RuntimeAlerts"))
            }
            .navigationTitle(Labels.guide)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "ipad.guide.finish", defaultValue: "开始使用", table: "RuntimeAlerts")) { showingGuide = false }
                        .accessibilityIdentifier("finishGuide")
                }
            }
        }
    }

    private func guideRow(_ title: String, icon: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).foregroundStyle(IPadTheme.accent).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }

    private func openFilePicker() {
        showingFiles = true
    }

    private func play(_ game: IPadGame) {
        Task {
            do {
                try await runtime.start(game, in: library)
            } catch let failure {
                error = IPadRuntimeMessages.failure(failure, doing: .launch)
            }
        }
    }

    private func importGames(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        importing = true
        defer { importing = false }
        var errors: [String] = []
        for url in urls {
            do {
                _ = try await library.importROM(url)
            } catch {
                errors.append(IPadRuntimeMessages.importFailure(error, fileName: url.lastPathComponent))
            }
        }
        if !errors.isEmpty { error = errors.joined(separator: "\n") }
    }
}

@MainActor
private struct IPadDSSetupView: View {
    @ObservedObject var library: IPadLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var result: String?
    private let filenames = ["bios7.bin", "bios9.bin", "firmware.bin"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(filenames, id: \.self) { name in
                        HStack {
                            Text(name).font(.system(.body, design: .monospaced))
                            Spacer()
                            Text(library.installedDSFiles.contains(name)
                                 ? String(localized: "ipad.dsSetup.imported", defaultValue: "已导入", table: "RuntimeAlerts")
                                 : String(localized: "ipad.dsSetup.notImported", defaultValue: "未导入", table: "RuntimeAlerts"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button(Labels.importFromFiles, systemImage: "folder") { picking = true }
                } footer: {
                    Text(String(localized: "ipad.dsSetup.importHint",
                                defaultValue: "需要时，选择从自己的 DS 主机备份的 BIOS 和固件文件。", table: "RuntimeAlerts"))
                }
                if let result {
                    Text(result)
                }
            }
            .navigationTitle(Labels.dsSystemFiles)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(Labels.done) { dismiss() }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { selection in
                switch selection {
                case .success(let urls):
                    Task { await importFiles(urls) }
                case .failure(let error):
                    result = IPadRuntimeMessages.importFailure(error, target: .dsSystemFiles)
                }
            }
        }
    }

    private func importFiles(_ urls: [URL]) async {
        var messages: [String] = []
        for url in urls {
            do {
                let name = try await library.importDSFile(url)
                messages.append(IPadRuntimeMessages.importedDSFile(name))
            } catch {
                messages.append(IPadRuntimeMessages.importFailure(error, fileName: url.lastPathComponent, target: .dsSystemFiles))
            }
        }
        result = messages.joined(separator: "\n")
    }
}

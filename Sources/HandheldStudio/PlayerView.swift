import AppKit
import ROMCatalog
import StudioCoreSupport
import SwiftUI
import UniformTypeIdentifiers

enum ScreenLayout: String, CaseIterable, Identifiable {
    // These values are stored in dsScreenLayout preferences.
    case stacked = "上下"
    case horizontal = "左右"
    case largeTop = "主屏放大"
    var id: Self { self }

    static var pickerTitle: LocalizedStringResource {
        .init("player.screenLayout.title", defaultValue: "双屏", table: "RuntimeAlerts", bundle: .main)
    }

    var title: LocalizedStringResource {
        switch self {
        case .stacked: .init("player.screenLayout.stacked", defaultValue: "上下", table: "RuntimeAlerts", bundle: .main)
        case .horizontal: .init("player.screenLayout.horizontal", defaultValue: "左右", table: "RuntimeAlerts", bundle: .main)
        case .largeTop: .init("player.screenLayout.largeTop", defaultValue: "主屏放大", table: "RuntimeAlerts", bundle: .main)
        }
    }
}

@MainActor
struct PlayerView: View {
    private struct CheatPresentation: Identifiable {
        let id: UUID
        let platform: Platform
        let entries: [GameCheat]
    }

    @ObservedObject var runtime: Runtime
    let game: Game
    let onClose: () -> Void
    /// Presents a failed cartridge import in the library after its player has closed.
    var onImportFailureWithoutSession: (@MainActor (any Error) -> Void)? = nil
    @AppStorage("dsScreenLayout") private var layout = ScreenLayout.stacked
    @AppStorage("displayFilter") private var filter = DisplayFilter.sharp
    @AppStorage("showFrameRate") private var showFrameRate = false
    @State private var showVolume = false
    @State private var showShortcuts = false
    @State private var showSnapshots = false
    @State private var cheatPresentation: CheatPresentation?
    @State private var showPrinter = false
    @State private var showEReader = false
    @State private var showThreeDSCamera = false
    @State private var showThreeDSStereo = false
    @State private var showThreeDSMotion = false
    private static let replayType = UTType(filenameExtension: "hhreplay", conformingTo: .data) ?? .data

    private var inputReplayActive: Bool { runtime.inputReplayMode != .idle }
    private var snapshotsUnavailable: Bool { inputReplayActive || runtime.isSnapshotOperationInProgress }
    private var isRecordingGIF: Bool { runtime.recordingFormat == .gif }

    var body: some View {
        let sessionIdentity = runtime.snapshotSessionIdentity
        VStack(spacing: 0) {
            header
            Divider().overlay(StudioTheme.line)
            ScreenView(video: runtime.video, layout: layout, filter: filter, linkTitles: linkTitles,
                       platform: game.platform, preferMetal: runtime.directMetalEnabled,
                       onMetalFailure: {
                guard runtime.snapshotSessionIdentity == sessionIdentity else { return }
                runtime.disableDirectMetalPresentation()
            }, onSoftwareMetalFailure: {
                guard runtime.snapshotSessionIdentity == sessionIdentity else { return }
                runtime.disableSoftwareMetalPresentation()
            }) { point, size in
                runtime.setTouch(point, size: size)
            }
            .id(sessionIdentity)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.039, green: 0.042, blue: 0.05))
            .overlay(alignment: .topLeading) {
                if runtime.recordingState == .recording {
                    Label(isRecordingGIF ? "GIF 录制中" : "录制中", systemImage: "record.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .padding(9).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if (runtime.paused && runtime.inputReplayMode != .finished) || runtime.rewinding {
                    Label(runtime.rewinding ? "回溯" : "已暂停",
                          systemImage: runtime.rewinding ? "backward.fill" : "pause.fill")
                        .font(.caption.weight(.medium))
                        .padding(9).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                        .padding(12)
                        .allowsHitTesting(false)
                } else if showFrameRate {
                    Text("\(runtime.framesPerSecond) FPS")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .padding(8).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            Divider().overlay(StudioTheme.line)
            controls
        }
        .onDisappear { runtime.setTouch(nil, size: .zero) }
        .onChange(of: game.id) { _, _ in showSnapshots = false }
        .sheet(item: $cheatPresentation) { presentation in
            CheatEditor(platform: presentation.platform, entries: presentation.entries) { entries in
                try await runtime.saveCheats(entries, sessionID: presentation.id)
            }
            .disabled(runtime.isSnapshotOperationInProgress)
            .onAppear { runtime.suspendInput(true) }
            .onDisappear { runtime.suspendInput(false) }
        }
        .sheet(isPresented: $showPrinter) {
            GameBoyPrinterView(runtime: runtime)
                .disabled(runtime.isSnapshotOperationInProgress)
                .onAppear { runtime.suspendInput(true) }
                .onDisappear { runtime.suspendInput(false) }
        }
        .sheet(isPresented: $showEReader) {
            EReaderScanSheet(runtime: runtime)
                .disabled(runtime.isSnapshotOperationInProgress)
                .onAppear { runtime.suspendInput(true) }
                .onDisappear { runtime.suspendInput(false) }
        }
        .sheet(isPresented: $showThreeDSCamera) {
            ThreeDSCameraSheet(runtime: runtime)
                .disabled(runtime.isSnapshotOperationInProgress)
                .onAppear { runtime.suspendInput(true) }
                .onDisappear { runtime.suspendInput(false) }
        }
    }

    private var linkTitles: (String, String)? {
        runtime.linkedGame.map { (game.title, $0.title) }
    }

    private var headerTitle: String {
        if runtime.linkedByInfrared { return "GBC 红外联机" }
        if runtime.linkedByGBAWireless { return "GBA 无线联机" }
        if runtime.linkedEReader { return "GBA e-Reader 联机" }
        if runtime.linkedGame != nil, let cable = game.platform.cable { return cable.title }
        return game.title
    }

    private var header: some View {
        HStack(spacing: 13) {
            Button(action: onClose) {
                Image(systemName: "chevron.left").frame(width: 14)
            }
            .help(runtime.dsLinkRole == nil ? "回到游戏库" : "结束 DS 联机")
            .accessibilityLabel(runtime.dsLinkRole == nil ? "回到游戏库" : "结束 DS 联机")
            .disabled(runtime.isSnapshotOperationInProgress)

            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.system(size: 21, weight: .semibold)).lineLimit(1)
                Text(runtime.dsLinkRole.map { "DS 联机 · 玩家 \($0)" } ?? platformDisplayName)
                    .font(.caption).foregroundStyle(StudioTheme.secondary)
                if let cartridge = game.slot2 {
                    Label(cartridge.rom.deletingPathExtension().lastPathComponent, systemImage: "rectangle.inset.filled")
                        .font(.caption).foregroundStyle(StudioTheme.orange).lineLimit(1)
                }
            }
            Spacer()
            if runtime.supportsThreeDSStereo {
                Button { showThreeDSStereo = true } label: {
                    Label {
                        Text(ThreeDSStereoMode.controlTitle)
                    } icon: {
                        Image(systemName: "eyeglasses")
                    }
                    .foregroundStyle(runtime.threeDSStereo.mode == .off ? Color.primary : StudioTheme.orange)
                }
                .fixedSize()
                .popover(isPresented: $showThreeDSStereo) {
                    ThreeDSStereoView(runtime: runtime)
                        .disabled(runtime.isSnapshotOperationInProgress)
                        .onAppear { runtime.suspendInput(true) }
                        .onDisappear { runtime.suspendInput(false) }
                }
                .help(Text(runtime.threeDSStereo.mode.tooltip))
                .disabled(runtime.isSnapshotOperationInProgress)
            }
            if game.platform == .ds || game.platform == .threeDS {
                Picker(selection: $layout) {
                    ForEach(ScreenLayout.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text(ScreenLayout.pickerTitle)
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
            DisplayFilterPicker(selection: $filter)
                .pickerStyle(.menu)
                .fixedSize()
            Button {
                NSApplication.shared.keyWindow?.toggleFullScreen(nil)
            } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
            .accessibilityLabel("切换全屏")
            .help("切换全屏")
        }
        .padding(.horizontal, 19)
        .padding(.vertical, 15)
        .background(StudioTheme.panel)
    }

    private var platformDisplayName: String {
        if runtime.gameBoyModel != .automatic { return runtime.gameBoyModel.title }
        if runtime.threeDSTexturePackActive {
            return "\(game.platform.name) · Vulkan \(runtime.threeDSResolution.rawValue)× · 材质包"
        }
        if runtime.threeDSResolution != .native {
            return "\(game.platform.name) · Vulkan \(runtime.threeDSResolution.title)"
        }
        let display = runtime.dsResolution == .native ? game.platform.name : "\(game.platform.name) · 3D \(runtime.dsResolution.title)"
        guard let dns = runtime.dsNetworkDNS else { return display }
        return "\(display) · DNS \(dns.address)"
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { runtime.togglePause() } label: {
                    Label(runtime.paused ? "继续" : "暂停", systemImage: runtime.paused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(StudioTheme.orange)
                .foregroundStyle(StudioTheme.background)
                .disabled(!runtime.canPause || runtime.inputReplayMode == .finished || runtime.isSnapshotOperationInProgress)

                if runtime.supportsInputReplay && runtime.paused && runtime.inputReplayMode != .finished {
                    Button { runtime.requestFrameStep() } label: {
                        Image(systemName: "forward.frame")
                    }
                    .accessibilityLabel("前进一帧")
                    .help("前进一帧 · ⌘ →")
                    .disabled(!runtime.canAdvanceOneFrame)
                }

                if runtime.canChangeSpeed {
                    Menu {
                        ForEach([1, 2, 4], id: \.self) { speed in
                            Button {
                                runtime.setSpeed(speed)
                            } label: {
                                if runtime.speed == speed { Label("\(speed)×", systemImage: "checkmark") }
                                else { Text("\(speed)×") }
                            }
                        }
                    } label: {
                        Label("\(runtime.speed)×", systemImage: "forward.fill").monospacedDigit()
                    }
                    .fixedSize()
                    .help("按住 Tab 或手柄右扳机可临时加速")
                    .disabled(inputReplayActive || runtime.isSnapshotOperationInProgress)
                }

                if runtime.supportsSnapshots {
                    Button {
                        showSnapshots.toggle()
                    } label: {
                        if runtime.isSnapshotOperationInProgress {
                            Label {
                                Text("即时存档")
                            } icon: {
                                ProgressView().controlSize(.small).accessibilityHidden(true)
                            }
                        } else {
                            Label("即时存档", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    .accessibilityValue(runtime.isSnapshotOperationInProgress ? "正在处理" : "")
                    .popover(isPresented: $showSnapshots, arrowEdge: .top) { snapshots }
                    .disabled(inputReplayActive)
                }

                if runtime.supportsRewind {
                    Button { runtime.requestRewindCheckpoint() } label: { Image(systemName: "backward.end") }
                        .accessibilityLabel("回溯一步")
                        .help("回溯一步，按住 Delete 或左扳机可连续回溯")
                        .disabled(!runtime.historyAvailable || inputReplayActive || runtime.isSnapshotOperationInProgress ||
                                  runtime.rewinding || runtime.rewindStepInProgress || runtime.frameStepInProgress)
                }

                Menu {
                    if let other = runtime.linkedGame {
                        Button(String(localized: "runtime.cartridgeSave.exportPlayerOne",
                                      defaultValue: "导出玩家 1 存档…", table: "RuntimeAlerts")) {
                            exportCartridgeSave(name: "\(game.title)-P1.sav")
                        }
                        Button(String(localized: "runtime.cartridgeSave.exportPlayerTwo",
                                      defaultValue: "导出玩家 2 存档…", table: "RuntimeAlerts")) {
                            exportCartridgeSave(name: "\(other.title)-P2.sav", secondPlayer: true)
                        }
                    } else if game.platform != .threeDS {
                        if runtime.canChangeSpeed {
                            Button(String(localized: "runtime.cartridgeSave.importMenu",
                                          defaultValue: "导入游戏内存档…", table: "RuntimeAlerts")) { importSave() }
                            .disabled(inputReplayActive)
                        }
                        Button(String(localized: "runtime.cartridgeSave.exportMenu",
                                      defaultValue: "导出游戏内存档…", table: "RuntimeAlerts")) {
                            exportCartridgeSave(name: "\(game.title).sav")
                        }
                        .disabled(runtime.inputReplayMode.isPlayback)
                        if runtime.supportsMBC3BatteryExchange {
                            Button(String(localized: "runtime.cartridgeSave.exportWithClockMenu",
                                          defaultValue: "导出游戏内存档和时钟…", table: "RuntimeAlerts")) {
                                exportCartridgeSave(name: "\(game.title).sav", includingGameBoyClock: true)
                            }
                            .disabled(runtime.inputReplayMode.isPlayback)
                        }
                    }
                    Button("保存截图…") {
                        exportCapture(.png, name: "\(game.title).png", handler: runtime.screenshot(to:sessionID:))
                    }
                    .disabled(runtime.isGameTransitionInProgress || runtime.isSnapshotOperationInProgress)
                    if runtime.supportsGameBoyPrinter, let sessionID = runtime.snapshotSessionIdentity {
                        let connected = runtime.gameBoyPrinterConnected
                        Button(connected ? "断开 GB 打印机" : "连接 GB 打印机") {
                            performCoreAction {
                                try await runtime.setGameBoyPrinterConnectedInBackground(!connected, sessionID: sessionID)
                            }
                        }
                        .disabled(inputReplayActive || runtime.isGameTransitionInProgress || runtime.isSnapshotOperationInProgress)
                        Button("查看打印内容…") { showPrinter = true }
                    }
                    if runtime.supportsCheats {
                        Button("作弊码…") {
                            guard let id = runtime.snapshotSessionIdentity else { return }
                            cheatPresentation = CheatPresentation(id: id, platform: game.platform, entries: runtime.cheats)
                        }
                        .disabled(inputReplayActive || runtime.isGameTransitionInProgress)
                    }
                    Button("录制游戏…") {
                        exportCapture(.mpeg4Movie, name: "\(game.title).mp4", handler: runtime.startRecording(to:sessionID:))
                    }
                    .disabled(runtime.recordingState != .idle || inputReplayActive || runtime.isGameTransitionInProgress)
                    Button("录制 GIF…") {
                        exportCapture(.gif, name: "\(game.title).gif",
                                      message: "GIF 最长 \(Int(GameplayGIFRecorder.maximumDuration)) 秒，仅录制游戏画面。",
                                      handler: runtime.startGIFRecording(to:sessionID:))
                    }
                    .disabled(runtime.recordingState != .idle || inputReplayActive || runtime.isGameTransitionInProgress)
                    Toggle("显示帧率", isOn: $showFrameRate)
                    Button("在 Finder 打开存档目录") {
                        var folder = runtime.currentSaveDirectory
                        if let save = ThreeDSSave(game: game) {
                            let archive = save.archiveDirectory(on: runtime.paths.azaharBuiltInSDCard(for: game))
                            if FileManager.default.fileExists(atPath: archive.path) { folder = archive }
                        }
                        if let folder { NSWorkspace.shared.open(folder) }
                    }
                    if runtime.canChangeSpeed {
                        Divider()
                        Button("重启游戏") { performCoreAction { try await runtime.reset() } }
                            .disabled(inputReplayActive)
                    }
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                .fixedSize()
                .disabled(runtime.isSnapshotOperationInProgress)

                if runtime.supportsInputReplay && !inputReplayActive {
                    Menu {
                        Button("录制输入…") { recordInput() }
                        Button("打开回放…") { openInputReplay() }
                    } label: {
                        Label("输入回放", systemImage: "gamecontroller")
                    }
                    .fixedSize()
                    .disabled(runtime.recordingState != .idle || runtime.isSnapshotOperationInProgress)
                }

                if runtime.supportsGameBoyPrinter && !runtime.gameBoyPrints.isEmpty {
                    Button { showPrinter = true } label: {
                        Label("\(runtime.gameBoyPrints.count)", systemImage: "printer").monospacedDigit()
                    }
                    .accessibilityLabel("打印内容")
                    .accessibilityValue("\(runtime.gameBoyPrints.count) 张")
                    .help("查看打印内容")
                    .disabled(runtime.isSnapshotOperationInProgress)
                }

                if !runtime.eReaderPlayers.isEmpty {
                    Button { showEReader = true } label: {
                        Label("添加点码", systemImage: "barcode.viewfinder")
                    }
                    .accessibilityLabel("添加 e-Reader 点码")
                    .disabled(runtime.isSnapshotOperationInProgress)
                }

                if runtime.supportsThreeDSCamera {
                    Button { showThreeDSCamera = true } label: {
                        Label("相机", systemImage: runtime.threeDSLiveCameraActive ? "camera.fill" : "camera")
                            .foregroundStyle(runtime.threeDSLiveCameraActive ? StudioTheme.orange : Color.primary)
                    }
                    .accessibilityLabel("设置 3DS 相机")
                    .accessibilityValue(runtime.threeDSLiveCameraActive ? "Mac 相机已开启" : "")
                    .help(runtime.threeDSLiveCameraActive ? "Mac 相机已开启" : runtime.threeDSCameraImage?.name ?? "设置 3DS 相机")
                    .disabled(runtime.isSnapshotOperationInProgress)
                }

                if runtime.supportsThreeDSMotion {
                    Button { showThreeDSMotion = true } label: {
                        Label("3DS 体感", systemImage: "gyroscope")
                            .foregroundStyle(runtime.threeDSInverted ? StudioTheme.orange : Color.primary)
                    }
                    .popover(isPresented: $showThreeDSMotion, arrowEdge: .top) {
                        ThreeDSMotionView(runtime: runtime)
                            .disabled(runtime.isSnapshotOperationInProgress)
                    }
                    .help(runtime.threeDSInverted ? "主机已倒置" : "模拟瞄准和主机倒置")
                    .disabled(runtime.isSnapshotOperationInProgress)
                }

                if runtime.supportsMicrophone {
                    Menu {
                        Button(runtime.microphoneClipName == nil ? "模拟吹气" : "输入所选音频") {
                            runtime.pulseMicrophone()
                        }
                        .disabled(runtime.paused || runtime.rewinding || runtime.microphoneActive ||
                                  runtime.dsLiveMicrophoneStarting || runtime.dsLiveMicrophoneActive)
                        Button("选择音频文件…") { chooseMicrophoneClip() }
                        if runtime.microphoneClipName != nil {
                            Button("恢复模拟吹气") {
                                applyMicrophoneClip(nil)
                            }
                        }
                        Divider()
                        if runtime.dsLiveMicrophoneActive || runtime.dsLiveMicrophoneStarting {
                            Button(runtime.dsLiveMicrophoneStarting ? "取消开启麦克风" : "关闭 Mac 实时麦克风") {
                                runtime.stopDSLiveMicrophone()
                            }
                        } else {
                            Button("开启 Mac 实时麦克风") {
                                Task {
                                    do { try await runtime.startDSLiveMicrophone() }
                                    catch { runtime.status = error.localizedDescription }
                                }
                            }
                            .disabled(runtime.paused || runtime.rewinding)
                        }
                    } label: {
                        if runtime.microphoneClipLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: runtime.microphoneActive || runtime.dsLiveMicrophoneActive ? "mic.fill" : "mic")
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel("DS 麦克风")
                    .help(runtime.dsLiveMicrophoneActive ? "DS 正在使用 Mac 麦克风"
                          : runtime.microphoneClipName ?? "DS 麦克风 · 按住 M 或左摇杆输入")
                    .disabled(inputReplayActive || runtime.isSnapshotOperationInProgress ||
                              runtime.isGameTransitionInProgress || runtime.microphoneClipLoading)
                }

                if runtime.recordingState == .recording {
                    Button { runtime.stopRecording() } label: {
                        Label(isRecordingGIF ? "停止 GIF" : "停止录制", systemImage: "stop.fill")
                    }
                } else if runtime.recordingState == .finishing {
                    let label = isRecordingGIF ? "正在保存 GIF" : "正在保存录像"
                    ProgressView().controlSize(.small).accessibilityLabel(label).help(label)
                }

                Spacer(minLength: 0)
                Button {
                    showVolume.toggle()
                } label: {
                    Image(systemName: volumeIcon)
                }
                .accessibilityLabel("音量")
                .accessibilityValue(runtime.muted ? "已静音" : volumePercentage)
                .help("调节游戏音量")
                .popover(isPresented: $showVolume, arrowEdge: .top) {
                    audioControls
                        .onAppear { runtime.suspendInput(true) }
                        .onDisappear { runtime.suspendInput(false) }
                }
                Button {
                    showShortcuts.toggle()
                } label: { Image(systemName: "keyboard") }
                .accessibilityLabel("按键说明")
                .help("按键说明")
                .popover(isPresented: $showShortcuts, arrowEdge: .top) { shortcuts }
            }
            if inputReplayActive { inputReplayControls }
            if let status = runtime.status {
                Text(status).font(.caption).foregroundStyle(StudioTheme.secondary)
                    .lineLimit(2).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 12)
        .background(StudioTheme.panel)
    }

    private var volumeIcon: String {
        if runtime.muted || runtime.volume == 0 { return "speaker.slash" }
        return runtime.volume < 0.5 ? "speaker.wave.1" : "speaker.wave.2"
    }

    private var volumePercentage: String {
        runtime.volume.formatted(.percent.precision(.fractionLength(0)))
    }

    private var audioControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("游戏音量").font(.headline)
                Spacer()
                Text(volumePercentage).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Slider(value: Binding(get: { runtime.volume }, set: { runtime.setVolume($0) }), in: 0...1, step: 0.01) {
                Text("游戏音量")
            }
            .labelsHidden()
            .accessibilityLabel("游戏音量")
            .accessibilityValue(volumePercentage)
            Toggle("静音", isOn: $runtime.muted)
        }
        .padding(16)
        .frame(width: 228)
    }

    @ViewBuilder
    private var inputReplayControls: some View {
        switch runtime.inputReplayMode {
        case .idle:
            EmptyView()
        case .recording:
            HStack(spacing: 12) {
                Label("正在录制输入", systemImage: "record.circle")
                    .foregroundStyle(.red)
                Text("\(runtime.inputReplayFrame) 帧")
                    .monospacedDigit().foregroundStyle(StudioTheme.secondary)
                Spacer()
                Button("停止并保存回放") { performCoreAction { try await runtime.stopInputRecordingInBackground() } }
            }
            .font(.callout)
        case .playing, .finished:
            HStack(spacing: 12) {
                Label(runtime.inputReplayMode == .finished ? "输入回放完成" : "正在回放输入",
                      systemImage: runtime.inputReplayMode == .finished ? "checkmark.circle" : "play.circle")
                if runtime.inputReplayFrameCount > 0 {
                    ProgressView(value: Double(runtime.inputReplayFrame), total: Double(runtime.inputReplayFrameCount))
                        .frame(minWidth: 40, maxWidth: 160)
                        .accessibilityLabel("输入回放进度")
                        .accessibilityValue("\(runtime.inputReplayFrame) / \(runtime.inputReplayFrameCount) 帧")
                    Text("\(runtime.inputReplayFrame) / \(runtime.inputReplayFrameCount) 帧")
                        .monospacedDigit().foregroundStyle(StudioTheme.secondary)
                }
                Spacer()
                Button(runtime.inputReplayMode == .finished ? "返回原进度" : "结束回放") {
                    performCoreAction { try await runtime.stopInputReplayInBackground() }
                }
                .help("回到打开回放前的游戏进度")
            }
            .font(.callout)
        }
    }

    private var snapshots: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("即时存档").font(.headline)
            ForEach(1...3, id: \.self) { index in
                let slot = runtime.slots.first { $0.id == index }
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.35))
                        if let preview = slot?.preview {
                            Image(nsImage: preview).resizable().scaledToFit().padding(2)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 58, height: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("栏位 \(index)").font(.callout.weight(.medium))
                        Text(slot?.date.formatted(date: .abbreviated, time: .shortened) ?? "空栏位")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(minWidth: 110, alignment: .leading)
                    Button("保存") {
                        runtime.performSnapshotAction(for: game.id) { try await runtime.saveSnapshot(index) }
                    }
                    .disabled(snapshotsUnavailable)
                    Button("读取") {
                        runtime.performSnapshotAction(for: game.id) {
                            try await runtime.loadSnapshot(index)
                        } onSuccess: {
                            showSnapshots = false
                        }
                    }
                    .disabled(slot == nil || snapshotsUnavailable)
                }
            }
            if !runtime.alternateThreeDSSlots.isEmpty {
                Divider()
                let compressed = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
                Text(compressed ? "原始备份的即时存档" : "压缩备份的即时存档").font(.subheadline)
                ForEach(runtime.alternateThreeDSSlots) { slot in
                    HStack(spacing: 12) {
                        Text(slot.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("读取另一格式的栏位 \(slot.id)") {
                            runtime.performSnapshotAction(for: game.id) {
                                try await runtime.loadSnapshot(slot.id, alternateThreeDSBackup: true)
                            } onSuccess: {
                                showSnapshots = false
                            }
                        }
                        .disabled(snapshotsUnavailable)
                    }
                }
            }
        }
        .padding(16)
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("按键").font(.headline)
            if runtime.linkedGame != nil {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
                    GridRow { Text(""); Text("玩家 1").bold(); Text("玩家 2").bold() }
                    GridRow { Text("方向"); Text("↑ ↓ ← →"); Text("I K J L") }
                    GridRow { Text("A / B"); Text("X / Z"); Text("G / F") }
                    GridRow { Text("L / R"); Text("Q / W"); Text("R / T") }
                    GridRow { Text("START / SELECT"); Text("Return / 右 Shift"); Text("1 / 2") }
                }
                .font(.callout)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
                    GridRow { Text("方向"); Text("↑ ↓ ← →") }
                    GridRow { Text("A / B / X / Y"); Text("X / Z / A / S") }
                    GridRow { Text("L / R"); Text("Q / W") }
                    GridRow { Text("START / SELECT"); Text("Return / 右 Shift") }
                    GridRow { Text("按住快进"); Text("Tab · 右扳机") }
                    GridRow { Text("按住回溯"); Text("Delete · 左扳机") }
                    if runtime.supportsMicrophone {
                        GridRow { Text("按住麦克风"); Text("M · 左摇杆按键") }
                    }
                    GridRow { Text("暂停"); Text("⌘ Space") }
                    if runtime.supportsInputReplay {
                        GridRow { Text("前进一帧（暂停时）"); Text("⌘ →") }
                    }
                }
                .font(.callout)
            }
        }
        .padding(17)
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation() }
        catch { runtime.status = error.localizedDescription }
    }

    private func importSave() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "runtime.cartridgeSave.importPanelTitle",
                             defaultValue: "导入游戏内存档", table: "RuntimeAlerts")
        if game.platform == .ds {
            panel.message = String(localized: "runtime.cartridgeSave.dsImportHint",
                                   defaultValue: "请选择这款游戏的原始 .sav、DeSmuME .dsv 或 NO$GBA .sav 存档。",
                                   table: "RuntimeAlerts")
        } else if runtime.supportsMBC3BatteryExchange {
            panel.message = String(localized: "runtime.cartridgeSave.gameBoyClockImportHint",
                                   defaultValue: "请选择这款游戏的原始 .sav 存档。MBC3 卡带也支持带时钟的 .sav。",
                                   table: "RuntimeAlerts")
        }
        chooseTransitionFile(panel) { url, paused in
            do {
                try await runtime.importSave(from: url, pausedAfterTransition: paused)
            } catch {
                guard !(error is CancellationError), runtime.game == nil, let onImportFailureWithoutSession else {
                    throw error
                }
                onImportFailureWithoutSession(error)
            }
        }
    }

    private func exportCartridgeSave(name: String, secondPlayer: Bool = false, includingGameBoyClock: Bool = false) {
        let session = runtime.snapshotSessionIdentity
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url, runtime.snapshotSessionIdentity == session else { return }
        performCoreAction {
            try await runtime.exportSave(to: url, secondPlayer: secondPlayer,
                                                     includingGameBoyClock: includingGameBoyClock)
        }
    }

    private func chooseMicrophoneClip() {
        let session = runtime.snapshotSessionIdentity
        runtime.suspendInput(true)
        defer { runtime.suspendInput(false) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "将音频的前 \(MicrophoneClip.maximumSeconds) 秒输入 DS 麦克风。"
        guard panel.runModal() == .OK, let url = panel.url, runtime.snapshotSessionIdentity == session else { return }
        applyMicrophoneClip(url)
    }

    private func applyMicrophoneClip(_ url: URL?) {
        guard let session = runtime.snapshotSessionIdentity else { return }
        performCoreAction {
            try await runtime.useMicrophoneClipInBackground(url, sessionID: session)
            runtime.status = url.map { "麦克风音频已选定。\($0.lastPathComponent)" } ?? "麦克风已恢复模拟吹气。"
        }
    }

    private func recordInput() {
        let panel = NSSavePanel()
        panel.title = "保存输入回放"
        panel.prompt = "开始录制"
        panel.allowedContentTypes = [Self.replayType]
        panel.nameFieldStringValue = "\(game.title).hhreplay"
        chooseTransitionFile(panel) { url, paused in
            try await runtime.startInputRecordingInBackground(to: url, pausedAfterTransition: paused)
        }
    }

    private func openInputReplay() {
        let panel = NSOpenPanel()
        panel.title = "打开输入回放"
        panel.prompt = "播放"
        panel.allowedContentTypes = [Self.replayType]
        chooseTransitionFile(panel) { url, paused in
            try await runtime.playInputReplayInBackground(from: url, pausedAfterTransition: paused)
        }
    }

    private func chooseTransitionFile(_ panel: NSSavePanel, action: @escaping @MainActor (URL, Bool) async throws -> Void) {
        let session = runtime.snapshotSessionIdentity
        let wasPaused = runtime.paused
        if !wasPaused { runtime.togglePause() }
        runtime.suspendInput(true)
        let response = panel.runModal()
        runtime.suspendInput(false)
        guard runtime.snapshotSessionIdentity == session else { return }
        guard response == .OK, let url = panel.url else {
            if !wasPaused { runtime.togglePause() }
            return
        }
        performCoreAction {
            do {
                try await action(url, wasPaused)
            } catch {
                if !wasPaused, runtime.game?.id == game.id, runtime.paused { runtime.togglePause() }
                throw error
            }
        }
    }

    private func performCoreAction(_ action: @escaping @MainActor () async throws -> Void) {
        let session = runtime.snapshotSessionIdentity
        Task { @MainActor in
            guard runtime.snapshotSessionIdentity == session, runtime.game?.id == game.id else { return }
            do { try await action() }
            catch is CancellationError { return }
            catch { runtime.status = RuntimeAlerts.message(for: error) }
        }
    }

    private func exportCapture(_ type: UTType, name: String, message: String? = nil,
                               handler: @escaping @MainActor (URL, UUID) async throws -> Void) {
        guard let sessionID = runtime.snapshotSessionIdentity else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        if let message { panel.message = message }
        guard panel.runModal() == .OK, let url = panel.url, runtime.snapshotSessionIdentity == sessionID else { return }
        performCoreAction { try await handler(url, sessionID) }
    }
}

@MainActor
private struct ScreenView: View {
    private enum Picture {
        case linked(CGImage, CGImage, titles: (String, String))
        case dual(DualPicture)
        case software(SoftwareDisplayRaster)
        case raster(CGImage)
    }

    private struct DualPicture {
        enum MetalSource {
            case native(MetalGameDisplay.Source)
            case software(SoftwareDisplayRaster)
        }

        let top: CGImage?
        let touch: CGImage?
        let topSource: CGRect
        let touchSource: CGRect
        let anaglyphRightSource: CGRect?
        let metalSource: MetalSource?
    }

    @ObservedObject var video: MacVideoPresentation
    let layout: ScreenLayout
    let filter: DisplayFilter
    let linkTitles: (String, String)?
    let platform: Platform
    let preferMetal: Bool
    let onMetalFailure: () -> Void
    let onSoftwareMetalFailure: @MainActor () -> Void
    let touch: (CGPoint?, CGSize) -> Void
    private let gap: CGFloat = 7

    private var picture: Picture? {
        let frame = video.frame
        if let linkTitles, let first = frame?.top, let second = frame?.touch {
            return .linked(first, second, titles: linkTitles)
        }
        if preferMetal, let metal = video.metalFrame,
           let screens = metal.screenBounds {
            return .dual(DualPicture(top: nil, touch: nil, topSource: screens.top, touchSource: screens.touch,
                                     anaglyphRightSource: nil, metalSource: .native(.shared(metal))))
        }
        guard let frame else { return nil }
        if let raster = frame.softwareRaster {
            if let screens = frame.softwareScreens {
                return .dual(DualPicture(top: nil, touch: nil, topSource: raster.anaglyph?.left ?? screens.top,
                                         touchSource: raster.anaglyph?.touch ?? screens.touch,
                                         anaglyphRightSource: raster.anaglyph?.right, metalSource: .software(raster)))
            }
            return .software(raster)
        }
        guard let full = frame.full else { return nil }
        if let dual = rasterPicture(frame, full: full) { return .dual(dual) }
        return .raster(full)
    }

    private func rasterPicture(_ frame: VideoFrame, full: CGImage) -> DualPicture? {
        guard let top = frame.top, let touch = frame.touch else { return nil }
        let topSource = CGRect(x: 0, y: 0, width: top.width, height: top.height)
        let touchSource = CGRect(x: (full.width - touch.width) / 2, y: top.height,
                                 width: touch.width, height: touch.height)
        // Decoded snapshot previews do not carry the core's packed RGBA pixels.
        let metalSource: DualPicture.MetalSource? = preferMetal && platform == .threeDS
            ? frame.pixels.map { .native(.raster(full, $0)) } : nil
        return DualPicture(top: top, touch: touch, topSource: topSource, touchSource: touchSource,
                           anaglyphRightSource: nil, metalSource: metalSource)
    }

    var body: some View {
        GeometryReader { geometry in
            Group {
                switch picture {
                case .linked(let first, let second, let titles):
                    linked(first, second, titles: titles, available: geometry.size)
                case .dual(let picture):
                    dual(picture, available: geometry.size)
                case .software(let raster):
                    singleSoftware(raster, available: geometry.size)
                case .raster(let image):
                    surface(image, size: fitted(CGSize(width: image.width, height: image.height), in: geometry.size),
                            acceptsTouch: false)
                case nil:
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel("模拟器画面")
    }

    private func linked(_ first: CGImage, _ second: CGImage, titles: (String, String), available: CGSize) -> some View {
        let size = fitted(CGSize(width: first.width, height: first.height),
                          in: CGSize(width: max(1, (available.width - gap) / 2), height: max(1, available.height - 26)))
        return HStack(spacing: gap) {
            player("玩家 1", title: titles.0, image: first, size: size)
            player("玩家 2", title: titles.1, image: second, size: size)
        }
    }

    private func player(_ label: String, title: String, image: CGImage, size: CGSize) -> some View {
        VStack(spacing: 9) {
            Text("\(label)  \(title)").font(.caption.weight(.semibold))
                .foregroundStyle(StudioTheme.secondary).lineLimit(1)
                .frame(width: size.width)
            surface(image, size: size, acceptsTouch: false)
        }
    }

    private func singleSoftware(_ raster: SoftwareDisplayRaster, available: CGSize) -> some View {
        let pixels = CGRect(x: 0, y: 0, width: raster.width, height: raster.height)
        let size = fitted(pixels.size, in: available)
        let screen = MetalGameScreen(source: pixels, destination: CGRect(origin: .zero, size: size))
        return ZStack {
            softwareDisplay(raster, screens: [screen], size: size)
            surface(nil, size: size, acceptsTouch: false)
        }
    }

    private func softwareDisplay(_ raster: SoftwareDisplayRaster, screens: [MetalGameScreen], size: CGSize) -> some View {
        SoftwareMetalDisplay(raster: raster, screens: screens, size: size, filter: filter,
                             performance: video.performance, onFailure: onSoftwareMetalFailure)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func dual(_ picture: DualPicture, available: CGSize) -> some View {
        let placement = dualPlacement(native: picture.topSource.size, lower: picture.touchSource.size, available: available)
        let screens = [MetalGameScreen(source: picture.topSource, destination: placement.top,
                                       anaglyphRightSource: picture.anaglyphRightSource),
                       MetalGameScreen(source: picture.touchSource, destination: placement.bottom)]
        return ZStack(alignment: .topLeading) {
            switch picture.metalSource {
            case .native(let source):
                MetalGameDisplay(source: source, screens: screens, size: placement.size, filter: filter,
                                 onFailure: onMetalFailure)
                    .frame(width: placement.size.width, height: placement.size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            case .software(let raster):
                softwareDisplay(raster, screens: screens, size: placement.size)
            case nil:
                EmptyView()
            }
            surface(picture.top, size: placement.top.size, acceptsTouch: false, drawsImage: picture.metalSource == nil)
                .offset(x: placement.top.minX, y: placement.top.minY)
            surface(picture.touch, size: placement.bottom.size, acceptsTouch: true, drawsImage: picture.metalSource == nil)
                .offset(x: placement.bottom.minX, y: placement.bottom.minY)
        }
        .frame(width: placement.size.width, height: placement.size.height, alignment: .topLeading)
    }

    private func dualPlacement(native: CGSize, lower: CGSize, available: CGSize) -> (top: CGRect, bottom: CGRect, size: CGSize) {
        switch layout {
        case .stacked:
            let combined = fitted(CGSize(width: max(native.width, lower.width), height: native.height + lower.height),
                                  in: CGSize(width: available.width, height: max(1, available.height - gap)))
            let scale = combined.height / (native.height + lower.height)
            let upper = CGRect(x: (combined.width - native.width * scale) / 2, y: 0,
                               width: native.width * scale, height: native.height * scale)
            let bottom = CGRect(x: (combined.width - lower.width * scale) / 2, y: upper.maxY + gap,
                                width: lower.width * scale, height: lower.height * scale)
            return (upper, bottom, CGSize(width: combined.width, height: combined.height + gap))
        case .horizontal, .largeTop:
            let proportion: CGFloat = layout == .largeTop ? 1.65 : 1
            let combined = fitted(CGSize(width: native.width * proportion + lower.width, height: native.height * proportion),
                                  in: CGSize(width: max(1, available.width - gap), height: available.height))
            let scale = combined.height / (native.height * proportion)
            let upper = CGRect(x: 0, y: 0, width: native.width * scale * proportion, height: combined.height)
            let bottom = CGRect(x: upper.maxX + gap, y: combined.height - lower.height * scale,
                                width: lower.width * scale, height: lower.height * scale)
            return (upper, bottom, CGSize(width: combined.width + gap, height: combined.height))
        }
    }

    private func fitted(_ native: CGSize, in viewport: CGSize) -> CGSize {
        let scale = max(0.01, min(viewport.width / native.width, viewport.height / native.height))
        return CGSize(width: native.width * scale, height: native.height * scale)
    }

    private func surface(_ image: CGImage?, size: CGSize, acceptsTouch: Bool, drawsImage: Bool = true) -> some View {
        Group {
            if drawsImage, let image {
                FilteredGameImage(image, filter: filter)
            } else {
                Color.clear.allowsHitTesting(false)
            }
        }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false) }
            .overlay {
                if acceptsTouch {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { touch($0.location, size) }
                                .onEnded { _ in touch(nil, size) }
                        )
                        .accessibilityLabel("触控下屏")
                }
            }
    }
}

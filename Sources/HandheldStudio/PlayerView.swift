import AppKit
import ROMCatalog
import SwiftUI
import UniformTypeIdentifiers

enum ScreenLayout: String, CaseIterable, Identifiable {
    case stacked = "上下"
    case horizontal = "左右"
    case largeTop = "主屏放大"
    var id: Self { self }
}

enum DisplayFilter: String, CaseIterable, Identifiable {
    case sharp = "原像素"
    case smooth = "平滑"
    case lcd = "LCD"
    var id: Self { self }
}

@MainActor
struct PlayerView: View {
    @ObservedObject var runtime: Runtime
    let game: Game
    let onClose: () -> Void
    @AppStorage("dsScreenLayout") private var layout = ScreenLayout.stacked
    @AppStorage("displayFilter") private var filter = DisplayFilter.sharp
    @AppStorage("showFrameRate") private var showFrameRate = false
    @State private var showVolume = false
    @State private var showShortcuts = false
    @State private var showSnapshots = false
    @State private var showCheats = false
    @State private var showPrinter = false
    @State private var showEReader = false
    @State private var showThreeDSCamera = false
    @State private var showThreeDSStereo = false
    @State private var showThreeDSMotion = false
    private static let replayType = UTType(filenameExtension: "hhreplay", conformingTo: .data) ?? .data

    private var inputReplayActive: Bool { runtime.inputReplayMode != .idle }
    private var isRecordingGIF: Bool { runtime.recordingFormat == .gif }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(StudioTheme.line)
            ScreenView(video: runtime.video, layout: layout, filter: filter, linkTitles: linkTitles) { point, size in
                runtime.setTouch(point, size: size)
            }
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
        .sheet(isPresented: $showCheats) {
            CheatEditor(platform: game.platform, entries: runtime.cheats, apply: runtime.saveCheats)
                .onAppear { runtime.suspendInput(true) }
                .onDisappear { runtime.suspendInput(false) }
        }
        .sheet(isPresented: $showPrinter) {
            GameBoyPrinterView(runtime: runtime)
                .onAppear { runtime.suspendInput(true) }
                .onDisappear { runtime.suspendInput(false) }
        }
        .sheet(isPresented: $showEReader) {
            EReaderScanSheet(runtime: runtime)
                .onAppear { runtime.suspendInput(true) }
                .onDisappear { runtime.suspendInput(false) }
        }
        .sheet(isPresented: $showThreeDSCamera) {
            ThreeDSCameraSheet(runtime: runtime)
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
                    Label("立体 3D", systemImage: "eyeglasses")
                        .foregroundStyle(runtime.threeDSStereo.mode == .off ? Color.primary : StudioTheme.orange)
                }
                .fixedSize()
                .popover(isPresented: $showThreeDSStereo) {
                    ThreeDSStereoView(runtime: runtime)
                        .onAppear { runtime.suspendInput(true) }
                        .onDisappear { runtime.suspendInput(false) }
                }
                .help("切换立体显示 · \(runtime.threeDSStereo.mode.rawValue)")
            }
            if game.platform == .ds || game.platform == .threeDS {
                Picker("双屏", selection: $layout) {
                    ForEach(ScreenLayout.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
            Picker("画面", selection: $filter) {
                ForEach(DisplayFilter.allCases) { Text($0.rawValue).tag($0) }
            }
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
                .disabled(!runtime.canPause || runtime.inputReplayMode == .finished)

                if runtime.supportsInputReplay && runtime.paused && runtime.inputReplayMode != .finished {
                    Button { runtime.advanceOneFrame() } label: {
                        Image(systemName: "forward.frame")
                    }
                    .accessibilityLabel("前进一帧")
                    .help("前进一帧 · ⌘ →")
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
                    .disabled(inputReplayActive)
                }

                if runtime.supportsSnapshots {
                    Button {
                        showSnapshots.toggle()
                    } label: {
                        Label("即时存档", systemImage: "clock.arrow.circlepath")
                    }
                    .popover(isPresented: $showSnapshots, arrowEdge: .top) { snapshots }
                    .disabled(inputReplayActive)
                }

                if runtime.supportsRewind {
                    Button { runtime.rewindOneCheckpoint() } label: { Image(systemName: "backward.end") }
                        .accessibilityLabel("回溯一步")
                        .help("回溯一步，按住 Delete 或左扳机可连续回溯")
                    .disabled(!runtime.historyAvailable || inputReplayActive)
                }

                Menu {
                    if let other = runtime.linkedGame {
                        Button("导出玩家 1 存档…") {
                            export(.data, name: "\(game.title)-P1.sav") { try runtime.exportSave(to: $0) }
                        }
                        Button("导出玩家 2 存档…") {
                            export(.data, name: "\(other.title)-P2.sav") { try runtime.exportSave(to: $0, secondPlayer: true) }
                        }
                    } else if game.platform != .threeDS {
                        if runtime.canChangeSpeed {
                            Button("导入游戏内存档…") { importSave() }
                                .disabled(inputReplayActive)
                        }
                        Button("导出游戏内存档…") {
                            export(.data, name: "\(game.title).sav") { try runtime.exportSave(to: $0) }
                        }
                        .disabled(runtime.inputReplayMode.isPlayback)
                        if runtime.supportsMBC3BatteryExchange {
                            Button("导出游戏内存档和时钟…") {
                                export(.data, name: "\(game.title).sav") { try runtime.exportSave(to: $0, includingGameBoyClock: true) }
                            }
                            .disabled(runtime.inputReplayMode.isPlayback)
                        }
                    }
                    Button("保存截图…") { export(.png, name: "\(game.title).png", handler: runtime.screenshot(to:)) }
                    if runtime.supportsGameBoyPrinter {
                        Button(runtime.gameBoyPrinterConnected ? "断开 GB 打印机" : "连接 GB 打印机") {
                            perform { try runtime.setGameBoyPrinterConnected(!runtime.gameBoyPrinterConnected) }
                        }
                        .disabled(inputReplayActive)
                        Button("查看打印内容…") { showPrinter = true }
                    }
                    if runtime.supportsCheats {
                        Button("作弊码…") { showCheats = true }
                            .disabled(inputReplayActive)
                    }
                    Button("录制游戏…") { export(.mpeg4Movie, name: "\(game.title).mp4", handler: runtime.startRecording(to:)) }
                        .disabled(runtime.recordingState != .idle || inputReplayActive)
                    Button("录制 GIF…") {
                        export(.gif, name: "\(game.title).gif",
                               message: "GIF 最长 \(Int(GameplayGIFRecorder.maximumDuration)) 秒，仅录制游戏画面。",
                               handler: runtime.startGIFRecording(to:))
                    }
                    .disabled(runtime.recordingState != .idle || inputReplayActive)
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
                        Button("重启游戏") { runtime.reset() }
                            .disabled(inputReplayActive)
                    }
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                .fixedSize()

                if runtime.supportsInputReplay && !inputReplayActive {
                    Menu {
                        Button("录制输入…") { recordInput() }
                        Button("打开回放…") { openInputReplay() }
                    } label: {
                        Label("输入回放", systemImage: "gamecontroller")
                    }
                    .fixedSize()
                    .disabled(runtime.recordingState != .idle)
                }

                if runtime.supportsGameBoyPrinter && !runtime.gameBoyPrints.isEmpty {
                    Button { showPrinter = true } label: {
                        Label("\(runtime.gameBoyPrints.count)", systemImage: "printer").monospacedDigit()
                    }
                    .accessibilityLabel("打印内容")
                    .accessibilityValue("\(runtime.gameBoyPrints.count) 张")
                    .help("查看打印内容")
                }

                if !runtime.eReaderPlayers.isEmpty {
                    Button { showEReader = true } label: {
                        Label("添加点码", systemImage: "barcode.viewfinder")
                    }
                    .accessibilityLabel("添加 e-Reader 点码")
                }

                if runtime.supportsThreeDSCamera {
                    Button { showThreeDSCamera = true } label: {
                        Label("相机", systemImage: runtime.threeDSLiveCameraActive ? "camera.fill" : "camera")
                            .foregroundStyle(runtime.threeDSLiveCameraActive ? StudioTheme.orange : Color.primary)
                    }
                    .accessibilityLabel("设置 3DS 相机")
                    .accessibilityValue(runtime.threeDSLiveCameraActive ? "Mac 相机已开启" : "")
                    .help(runtime.threeDSLiveCameraActive ? "Mac 相机已开启" : runtime.threeDSCameraImage?.name ?? "设置 3DS 相机")
                }

                if runtime.supportsThreeDSMotion {
                    Button { showThreeDSMotion = true } label: {
                        Label("3DS 体感", systemImage: "gyroscope")
                            .foregroundStyle(runtime.threeDSInverted ? StudioTheme.orange : Color.primary)
                    }
                    .popover(isPresented: $showThreeDSMotion, arrowEdge: .top) {
                        ThreeDSMotionView(runtime: runtime)
                    }
                    .help(runtime.threeDSInverted ? "主机已倒置" : "模拟瞄准和主机倒置")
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
                                perform {
                                    try runtime.useMicrophoneClip(nil)
                                    runtime.status = "麦克风已恢复模拟吹气。"
                                }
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
                        Image(systemName: runtime.microphoneActive || runtime.dsLiveMicrophoneActive ? "mic.fill" : "mic")
                    }
                    .fixedSize()
                    .accessibilityLabel("DS 麦克风")
                    .help(runtime.dsLiveMicrophoneActive ? "DS 正在使用 Mac 麦克风"
                          : runtime.microphoneClipName ?? "DS 麦克风 · 按住 M 或左摇杆输入")
                    .disabled(inputReplayActive)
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
                Button("停止并保存回放") { perform { try runtime.stopInputRecording() } }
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
                    perform { try runtime.stopInputReplay() }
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
                    Button("保存") { perform { try runtime.saveSnapshot(index) } }
                        .disabled(inputReplayActive)
                    Button("读取") {
                        perform {
                            try runtime.loadSnapshot(index)
                            showSnapshots = false
                        }
                    }
                    .disabled(slot == nil || inputReplayActive)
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
                            perform {
                                try runtime.loadSnapshot(slot.id, alternateThreeDSBackup: true)
                                showSnapshots = false
                            }
                        }
                        .disabled(inputReplayActive)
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
        panel.title = "导入游戏内存档"
        if game.platform == .ds {
            panel.message = "请选择这款游戏的原始 .sav、DeSmuME .dsv 或 NO$GBA .sav 存档。"
        } else if runtime.supportsMBC3BatteryExchange {
            panel.message = "请选择这款游戏的原始 .sav 存档。MBC3 卡带也支持带时钟的 .sav。"
        }
        choosePausedFile(panel) { try runtime.importSave(from: $0) }
    }

    private func chooseMicrophoneClip() {
        runtime.suspendInput(true)
        defer { runtime.suspendInput(false) }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "将音频的前 \(MicrophoneClip.maximumSeconds) 秒输入 DS 麦克风。"
        if panel.runModal() == .OK, let url = panel.url {
            perform {
                try runtime.useMicrophoneClip(url)
                runtime.status = "麦克风音频已选定。\(url.lastPathComponent)"
            }
        }
    }

    private func recordInput() {
        let panel = NSSavePanel()
        panel.title = "保存输入回放"
        panel.prompt = "开始录制"
        panel.allowedContentTypes = [Self.replayType]
        panel.nameFieldStringValue = "\(game.title).hhreplay"
        choosePausedFile(panel) { try runtime.startInputRecording(to: $0) }
    }

    private func openInputReplay() {
        let panel = NSOpenPanel()
        panel.title = "打开输入回放"
        panel.prompt = "播放"
        panel.allowedContentTypes = [Self.replayType]
        choosePausedFile(panel) { try runtime.playInputReplay(from: $0) }
    }

    private func choosePausedFile(_ panel: NSSavePanel, action: (URL) throws -> Void) {
        let wasPaused = runtime.paused
        if !wasPaused { runtime.togglePause() }
        runtime.suspendInput(true)
        let response = panel.runModal()
        runtime.suspendInput(false)
        if !wasPaused { runtime.togglePause() }
        if response == .OK, let url = panel.url { perform { try action(url) } }
    }

    private func export(_ type: UTType, name: String, message: String? = nil, handler: (URL) throws -> Void) {
        let panel = NSSavePanel()
        if type != .data { panel.allowedContentTypes = [type] }
        panel.nameFieldStringValue = name
        if let message { panel.message = message }
        if panel.runModal() == .OK, let url = panel.url { perform { try handler(url) } }
    }
}

@MainActor
private struct ScreenView: View {
    @ObservedObject var video: VideoFeed
    let layout: ScreenLayout
    let filter: DisplayFilter
    let linkTitles: (String, String)?
    let touch: (CGPoint?, CGSize) -> Void
    private let gap: CGFloat = 7

    var body: some View {
        GeometryReader { geometry in
            if let frame = video.frame {
                Group {
                    if let top = frame.top, let bottom = frame.touch {
                        if let linkTitles {
                            linked(top, bottom, titles: linkTitles, available: geometry.size)
                        } else {
                            dual(top: top, bottom: bottom, available: geometry.size)
                        }
                    } else {
                        surface(frame.full, size: fitted(
                            CGSize(width: frame.full.width, height: frame.full.height),
                            in: geometry.size
                        ), acceptsTouch: false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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

    private func dual(top: CGImage, bottom: CGImage, available: CGSize) -> some View {
        let native = CGSize(width: top.width, height: top.height)
        let lower = CGSize(width: bottom.width, height: bottom.height)
        return Group {
            switch layout {
            case .stacked:
                let combined = fitted(CGSize(width: max(native.width, lower.width), height: native.height + lower.height),
                                      in: CGSize(width: available.width, height: max(1, available.height - gap)))
                let scale = combined.height / (native.height + lower.height)
                VStack(spacing: gap) {
                    surface(top, size: CGSize(width: native.width * scale, height: native.height * scale), acceptsTouch: false)
                    surface(bottom, size: CGSize(width: lower.width * scale, height: lower.height * scale), acceptsTouch: true)
                }
            case .horizontal, .largeTop:
                let proportion: CGFloat = layout == .largeTop ? 1.65 : 1
                let combined = fitted(CGSize(width: native.width * proportion + lower.width, height: native.height * proportion),
                                      in: CGSize(width: max(1, available.width - gap), height: available.height))
                let scale = combined.height / (native.height * proportion)
                HStack(alignment: .bottom, spacing: gap) {
                    surface(top, size: CGSize(width: native.width * scale * proportion, height: combined.height), acceptsTouch: false)
                    surface(bottom, size: CGSize(width: lower.width * scale, height: lower.height * scale), acceptsTouch: true)
                }
            }
        }
    }

    private func fitted(_ native: CGSize, in viewport: CGSize) -> CGSize {
        let scale = max(0.01, min(viewport.width / native.width, viewport.height / native.height))
        return CGSize(width: native.width * scale, height: native.height * scale)
    }

    private func surface(_ image: CGImage, size: CGSize, acceptsTouch: Bool) -> some View {
        Image(decorative: image, scale: 1)
            .interpolation(filter == .smooth ? .high : .none)
            .resizable()
            .frame(width: size.width, height: size.height)
            .overlay {
                if filter == .lcd {
                    Canvas { context, bounds in
                        let step = bounds.height / CGFloat(image.height)
                        guard step >= 2 else { return }
                        var scan = Path()
                        for line in 0..<image.height {
                            scan.addRect(CGRect(x: 0, y: CGFloat(line) * step, width: bounds.width, height: 0.65))
                        }
                        context.fill(scan, with: .color(.black.opacity(0.26)))
                    }
                    .allowsHitTesting(false)
                }
            }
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

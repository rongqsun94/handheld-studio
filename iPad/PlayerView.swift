import Combine
import GameController
import ROMCatalog
import StudioCoreSupport
import SwiftUI

private enum TouchControlsVisibility: String {
    case automatic, visible, hidden
}

@MainActor
struct IPadPlayerView: View {
    @ObservedObject var runtime: IPadRuntime
    let game: IPadGame
    @AppStorage("TouchControlsVisibility") private var touchControlsVisibility = TouchControlsVisibility.automatic
    @AppStorage("displayFilter") private var filter = DisplayFilter.sharp
    @State private var showingVolume = false
    @State private var showingCheats = false
    @State private var workingWithState = false
    @State private var error: String?

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            VStack(spacing: 10) {
                videoSurface(sideBySide: landscape)
                    .disabled(runtime.isTransitioning)
                if showingControls {
                    IPadTouchControls(platform: game.platform, compact: landscape && geometry.size.width >= 480,
                                      setButton: runtime.setButton)
                        .disabled(runtime.isPaused)
                        .opacity(runtime.isPaused ? 0.55 : 1)
                }
            }
        }
        .padding([.horizontal, .bottom], 12)
        .navigationTitle(game.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(String(localized: "ipad.player.backToLibrary", defaultValue: "游戏库", table: "RuntimeAlerts"),
                       systemImage: "chevron.backward") { Task { await runtime.stop() } }
                    .disabled(runtime.isTransitioning || workingWithState)
                    .accessibilityIdentifier("returnToLibrary")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(runtime.isPaused
                       ? String(localized: "ipad.player.resume", defaultValue: "继续", table: "RuntimeAlerts")
                       : String(localized: "ipad.player.pause", defaultValue: "暂停", table: "RuntimeAlerts"),
                       systemImage: runtime.isPaused ? "play.fill" : "pause.fill") {
                    if runtime.isPaused { runtime.resume() } else { runtime.pause() }
                }
                .disabled(runtime.isTransitioning)
                .accessibilityIdentifier("toggleEmulationPause")
                volumeButton
                Menu(String(localized: "ipad.player.playMenu", defaultValue: "游玩菜单", table: "RuntimeAlerts"), systemImage: "ellipsis.circle") {
                    Button(String(localized: "ipad.player.writeQuickSave", defaultValue: "写入即时存档", table: "RuntimeAlerts"),
                           systemImage: "square.and.arrow.down") { attempt(.saveState, runtime.saveState) }
                        .disabled(workingWithState || runtime.isTransitioning)
                        .accessibilityIdentifier("writeQuickSave")
                    Button(String(localized: "ipad.player.readQuickSave", defaultValue: "读取即时存档", table: "RuntimeAlerts"),
                           systemImage: "arrow.counterclockwise") { attempt(.loadState, runtime.loadState) }
                        .disabled(!runtime.hasSaveState || workingWithState || runtime.isTransitioning)
                        .accessibilityIdentifier("readQuickSave")
                    if runtime.supportsCheats {
                        Button(IPadRuntimeMessages.Labels.cheats, systemImage: "wand.and.stars") {
                            runtime.pause()
                            showingCheats = true
                        }
                        .accessibilityIdentifier("openCheatList")
                    }
                    Menu {
                        DisplayFilterPicker(selection: $filter)
                            .pickerStyle(.inline)
                    } label: {
                        Label {
                            Text(DisplayFilterPicker.title)
                        } icon: {
                            Image(systemName: "display")
                        }
                    }
                    .accessibilityIdentifier("displayFilterOptions")
                    Menu(touchControlsLabel, systemImage: "gamecontroller") {
                        Picker(touchControlsLabel, selection: $touchControlsVisibility) {
                            Text(runtime.hasHardwareKeyboard
                                 ? String(localized: "ipad.player.touchControlsKeyboard", defaultValue: "自动（键盘已连接）", table: "RuntimeAlerts")
                                 : String(localized: "ipad.player.touchControlsAutomatic", defaultValue: "自动", table: "RuntimeAlerts"))
                                .tag(TouchControlsVisibility.automatic)
                                .accessibilityIdentifier("touchControlsAutomatic")
                            Text(String(localized: "ipad.player.touchControlsVisible", defaultValue: "始终显示", table: "RuntimeAlerts"))
                                .tag(TouchControlsVisibility.visible)
                                .accessibilityIdentifier("touchControlsVisible")
                            Text(String(localized: "ipad.player.touchControlsHidden", defaultValue: "始终隐藏", table: "RuntimeAlerts"))
                                .tag(TouchControlsVisibility.hidden)
                                .accessibilityIdentifier("touchControlsHidden")
                        }
                        .pickerStyle(.inline)
                    }
                    .accessibilityIdentifier("touchControlsOptions")
                }
                .disabled(runtime.isTransitioning)
                .accessibilityIdentifier("playMenu")
            }
        }
        .alert(String(localized: "ipad.player.actionFailed", defaultValue: "游玩操作失败", table: "RuntimeAlerts"), isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button(IPadRuntimeMessages.Labels.okay, role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .sheet(isPresented: $showingCheats) {
            IPadCheatsView(runtime: runtime)
        }
        .onAppear(perform: runtime.refreshKeyboardConnection)
        .onReceive(Publishers.Merge(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect),
                                    NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect))) { _ in
            runtime.refreshKeyboardConnection()
        }
    }

    private var showingControls: Bool {
        switch touchControlsVisibility {
        case .automatic: !runtime.hasHardwareKeyboard
        case .visible: true
        case .hidden: false
        }
    }

    private var touchControlsLabel: String {
        String(localized: "ipad.player.touchControls", defaultValue: "触屏按键", table: "RuntimeAlerts")
    }

    private func videoSurface(sideBySide: Bool) -> some View {
        IPadVideoSurface(video: runtime.video, sideBySide: sideBySide, isPaused: runtime.isPaused, filter: filter,
                         resume: { runtime.resume() }, setTouch: touch, useCPUFallback: runtime.useCPUFallback(for:))
    }

    private var volumeButton: some View {
        Button(String(localized: "ipad.player.volume", defaultValue: "音量", table: "RuntimeAlerts"),
               systemImage: runtime.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") {
            showingVolume.toggle()
        }
        .popover(isPresented: $showingVolume) {
            Slider(value: $runtime.volume, in: 0...1) {
                Text(String(localized: "ipad.player.gameVolume", defaultValue: "游戏音量", table: "RuntimeAlerts"))
            } minimumValueLabel: {
                Image(systemName: "speaker.fill")
            } maximumValueLabel: {
                Image(systemName: "speaker.wave.3.fill")
            }
            .frame(minWidth: 230)
            .padding()
            .presentationCompactAdaptation(.popover)
        }
    }

    private func touch(_ location: CGPoint?) {
        if let location {
            runtime.setTouch(x: Double(location.x), y: Double(location.y))
        } else {
            runtime.endTouch()
        }
    }

    private func attempt(_ action: IPadRuntimeMessages.Operation, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !workingWithState else { return }
        workingWithState = true
        Task {
            defer { workingWithState = false }
            do { try await operation() } catch { self.error = IPadRuntimeMessages.failure(error, doing: action) }
        }
    }
}

@MainActor
private struct IPadVideoSurface: View {
    @ObservedObject var video: IPadVideoFeed
    let sideBySide: Bool
    let isPaused: Bool
    let filter: DisplayFilter
    let resume: () -> Void
    let setTouch: (CGPoint?) -> Void
    let useCPUFallback: @MainActor (UUID) -> Void
    private let gap: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let frame = video.frame {
                    display(frame, available: geometry.size)
                } else if !isPaused {
                    ProgressView(video.stateRevision == 0 ? IPadRuntimeMessages.Labels.startingGame
                                 : String(localized: "ipad.player.restoringPicture", defaultValue: "正在恢复游戏画面…", table: "RuntimeAlerts"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            if isPaused {
                VStack(spacing: 12) {
                    if video.frame == nil, video.stateRevision > 0 {
                        Text(String(localized: "ipad.player.resumeForPicture",
                                    defaultValue: "存档已读取，继续游戏后显示画面", table: "RuntimeAlerts"))
                            .font(.callout)
                            .foregroundStyle(.white)
                    }
                    Button(String(localized: "ipad.player.resumeGame", defaultValue: "继续游戏", table: "RuntimeAlerts"),
                           systemImage: "play.fill", action: resume)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("resumeEmulation")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.56))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onChange(of: sideBySide) { _, _ in setTouch(nil) }
        .onDisappear { setTouch(nil) }
    }

    @ViewBuilder
    private func display(_ frame: IPadVideoFeed.Presentation, available: CGSize) -> some View {
        switch frame.content {
        case .metal(let source):
            if let raster = source.raster { displayMetal(raster, frame: source, available: available) }
        case .cpu(let picture):
            displayCPU(picture, available: available)
        }
    }

    private func displayMetal(_ raster: SoftwareDisplayRaster, frame: SoftwareEmulationWorker.Frame,
                              available: CGSize) -> some View {
        let fullFrame = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let bounds = frame.dsScreenBounds
        let panes = layoutScreens(top: bounds?.top ?? fullFrame, touch: bounds?.touch, available: available)
        let sessionID = frame.sessionID

        return ZStack {
            if !panes.top.destination.isEmpty {
                SoftwareMetalDisplay(raster: raster, screens: [panes.top, panes.touch].compactMap { $0 },
                                     size: available, filter: filter, performance: video.performance) {
                    useCPUFallback(sessionID)
                }
                .frame(width: available.width, height: available.height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            screen(nil, in: panes.top.destination)
            if let touch = panes.touch {
                screen(nil, in: touch.destination, acceptsTouch: true)
            }
        }
        .frame(width: available.width, height: available.height)
    }

    private func displayCPU(_ picture: CPUFrame, available: CGSize) -> some View {
        let top = picture.top ?? picture.full
        let touch = picture.touch
        let panes = layoutScreens(top: CGRect(x: 0, y: 0, width: top.width, height: top.height),
                                 touch: touch.map { CGRect(x: 0, y: 0, width: $0.width, height: $0.height) },
                                 available: available)

        return ZStack {
            screen(top, in: panes.top.destination)
            if let touch, let touchPane = panes.touch {
                screen(touch, in: touchPane.destination, acceptsTouch: true)
            }
        }
        .frame(width: available.width, height: available.height)
    }

    private func screen(_ image: CGImage?, in destination: CGRect, acceptsTouch: Bool = false) -> some View {
        let label = Text(acceptsTouch
                         ? String(localized: "ipad.player.dsLowerScreen", defaultValue: "DS 下屏", table: "RuntimeAlerts")
                         : String(localized: "ipad.player.screen", defaultValue: "模拟器画面", table: "RuntimeAlerts"))
        return Group {
            if let image {
                FilteredGameImage(image, filter: filter, label: label)
            } else {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(.isImage)
            }
        }
        .frame(width: destination.width, height: destination.height)
        .accessibilityIdentifier(acceptsTouch ? "emulatorTouchScreen" : "emulatorPrimaryScreen")
        .overlay {
            if acceptsTouch {
                IPadTouchSurface(track: setTouch)
                    .accessibilityLabel(String(localized: "ipad.player.dsTouchScreen", defaultValue: "DS 触控下屏", table: "RuntimeAlerts"))
            }
        }
        .position(x: destination.midX, y: destination.midY)
    }

    private func layoutScreens(top: CGRect, touch: CGRect?, available: CGSize)
        -> (top: MetalGameScreen, touch: MetalGameScreen?) {
        guard let touch else {
            let destination = centered(fit(top.size, inside: available), in: available)
            return (MetalGameScreen(source: top, destination: destination, cornerRadius: 0), nil)
        }

        let viewport = sideBySide
            ? CGSize(width: max(0, (available.width - gap) / 2), height: available.height)
            : CGSize(width: available.width, height: max(0, (available.height - gap) / 2))
        let topSize = fit(top.size, inside: viewport)
        let touchSize = fit(touch.size, inside: viewport)
        var topDestination = centered(topSize, in: available)
        var touchDestination = centered(touchSize, in: available)
        if sideBySide {
            topDestination.origin.x = (available.width - topSize.width - gap - touchSize.width) / 2
            touchDestination.origin.x = topDestination.maxX + gap
        } else {
            topDestination.origin.y = (available.height - topSize.height - gap - touchSize.height) / 2
            touchDestination.origin.y = topDestination.maxY + gap
        }
        return (MetalGameScreen(source: top, destination: topDestination, cornerRadius: 0),
                MetalGameScreen(source: touch, destination: touchDestination, cornerRadius: 0))
    }

    private func centered(_ size: CGSize, in viewport: CGSize) -> CGRect {
        CGRect(x: (viewport.width - size.width) / 2, y: (viewport.height - size.height) / 2,
               width: size.width, height: size.height)
    }

    private func fit(_ size: CGSize, inside viewport: CGSize) -> CGSize {
        let scale = max(0, min(viewport.width / size.width, viewport.height / size.height))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

@MainActor
private struct IPadCheatsView: View {
    @ObservedObject var runtime: IPadRuntime
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var code = ""
    @State private var error: String?
    @State private var updating = false

    var body: some View {
        NavigationStack {
            Form {
                if !runtime.cheats.isEmpty {
                    Section(String(localized: "ipad.cheats.saved", defaultValue: "已添加", table: "RuntimeAlerts")) {
                        ForEach(runtime.cheats) { cheat in
                            Toggle(isOn: Binding(
                                get: { runtime.cheats.first { $0.id == cheat.id }?.enabled ?? false },
                                set: { enabled in attempt { try await runtime.setCheat(id: cheat.id, enabled: enabled) } }
                            )) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(cheat.title)
                                    Text(cheat.code).font(.system(.footnote, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button(String(localized: "ipad.cheats.delete", defaultValue: "删除", table: "RuntimeAlerts"),
                                       role: .destructive) {
                                    attempt { try await runtime.removeCheat(id: cheat.id) }
                                }
                                .accessibilityIdentifier("deleteCheat")
                            }
                        }
                    }
                }
                Section(String(localized: "ipad.cheats.new", defaultValue: "添加代码", table: "RuntimeAlerts")) {
                    TextField(String(localized: "ipad.cheats.name", defaultValue: "名称", table: "RuntimeAlerts"), text: $title)
                        .accessibilityIdentifier("cheatName")
                    TextField(String(localized: "ipad.cheats.code", defaultValue: "金手指代码", table: "RuntimeAlerts"),
                              text: $code, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .lineLimit(2...5)
                        .accessibilityIdentifier("cheatCode")
                    Button(String(localized: "ipad.cheats.add", defaultValue: "添加", table: "RuntimeAlerts")) {
                        attempt {
                            try await runtime.addCheat(title: title, code: code)
                            title = ""
                            code = ""
                        }
                    }
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("addCheat")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                }
            }
            .disabled(updating)
            .navigationTitle(IPadRuntimeMessages.Labels.cheats)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(IPadRuntimeMessages.Labels.done) { dismiss() }
                        .accessibilityIdentifier("closeCheatList")
                }
            }
        }
    }

    private func attempt(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !updating else { return }
        updating = true
        error = nil
        Task {
            defer { updating = false }
            do { try await operation() } catch { self.error = IPadRuntimeMessages.failure(error, doing: .updateCheats) }
        }
    }
}

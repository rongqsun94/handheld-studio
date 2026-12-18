import Combine
import GameController
import ROMCatalog
import SwiftUI

private enum TouchControlsVisibility: String {
    case automatic, visible, hidden
}

@MainActor
struct IPadPlayerView: View {
    @ObservedObject var runtime: IPadRuntime
    let game: IPadGame
    @AppStorage("TouchControlsVisibility") private var touchControlsVisibility = TouchControlsVisibility.automatic
    @State private var showingVolume = false
    @State private var showingCheats = false
    @State private var error: String?

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            VStack(spacing: 10) {
                IPadVideoSurface(video: runtime.video, sideBySide: landscape, setTouch: touch)
                    .overlay {
                        if runtime.isPaused {
                            Button("继续游戏", systemImage: "play.fill", action: runtime.resume)
                                .buttonStyle(.borderedProminent)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.black.opacity(0.56))
                        }
                    }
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
                Button("游戏库", systemImage: "chevron.backward", action: runtime.stop)
                    .accessibilityIdentifier("returnToLibrary")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(runtime.isPaused ? "继续" : "暂停", systemImage: runtime.isPaused ? "play.fill" : "pause.fill") {
                    if runtime.isPaused { runtime.resume() } else { runtime.pause() }
                }
                volumeButton
                Menu("游玩菜单", systemImage: "ellipsis.circle") {
                    Button("写入即时存档", systemImage: "square.and.arrow.down") { attempt(runtime.saveState) }
                        .accessibilityIdentifier("writeQuickSave")
                    Button("读取即时存档", systemImage: "arrow.counterclockwise") { attempt(runtime.loadState) }
                        .disabled(!runtime.hasSaveState)
                        .accessibilityIdentifier("readQuickSave")
                    if runtime.supportsCheats {
                        Button("金手指", systemImage: "wand.and.stars") {
                            runtime.pause()
                            showingCheats = true
                        }
                    }
                    Menu("触屏按键", systemImage: "gamecontroller") {
                        Picker("触屏按键", selection: $touchControlsVisibility) {
                            Text(runtime.hasHardwareKeyboard ? "自动（键盘已连接）" : "自动")
                                .tag(TouchControlsVisibility.automatic)
                                .accessibilityIdentifier("touchControlsAutomatic")
                            Text("始终显示")
                                .tag(TouchControlsVisibility.visible)
                                .accessibilityIdentifier("touchControlsVisible")
                            Text("始终隐藏")
                                .tag(TouchControlsVisibility.hidden)
                                .accessibilityIdentifier("touchControlsHidden")
                        }
                        .pickerStyle(.inline)
                    }
                    .accessibilityIdentifier("touchControlsOptions")
                }
                .accessibilityIdentifier("playMenu")
            }
        }
        .alert("游玩操作失败", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("好", role: .cancel) { error = nil }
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

    private var volumeButton: some View {
        Button("音量", systemImage: runtime.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") {
            showingVolume.toggle()
        }
        .popover(isPresented: $showingVolume) {
            Slider(value: $runtime.volume, in: 0...1) {
                Text("游戏音量")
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

    private func attempt(_ operation: () throws -> Void) {
        do { try operation() } catch { self.error = error.localizedDescription }
    }
}

@MainActor
private struct IPadVideoSurface: View {
    @ObservedObject var video: IPadVideoFeed
    let sideBySide: Bool
    let setTouch: (CGPoint?) -> Void
    private let gap: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            Group {
                if let frame = video.frame {
                    if let touch = frame.touch {
                        dualScreen(frame.top, touch, available: geometry.size)
                    } else {
                        screen(frame.top, size: fit(frame.top, inside: geometry.size))
                    }
                } else {
                    ProgressView("正在启动游戏…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black, in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onChange(of: sideBySide) { _, _ in setTouch(nil) }
        .onDisappear { setTouch(nil) }
    }

    private func dualScreen(_ top: CGImage, _ touch: CGImage, available: CGSize) -> some View {
        let side = sideBySide
            ? CGSize(width: max(0, (available.width - gap) / 2), height: available.height)
            : CGSize(width: available.width, height: max(0, (available.height - gap) / 2))
        let layout = sideBySide ? AnyLayout(HStackLayout(spacing: gap)) : AnyLayout(VStackLayout(spacing: gap))
        return layout {
            screen(top, size: fit(top, inside: side))
            screen(touch, size: fit(touch, inside: side), acceptsTouch: true)
        }
    }

    private func screen(_ image: CGImage, size: CGSize, acceptsTouch: Bool = false) -> some View {
        Image(image, scale: 1, label: Text(acceptsTouch ? "DS 下屏" : "模拟器画面"))
            .resizable()
            .interpolation(.none)
            .frame(width: size.width, height: size.height)
            .accessibilityIdentifier(acceptsTouch ? "emulatorTouchScreen" : "emulatorPrimaryScreen")
            .overlay {
                if acceptsTouch {
                    IPadTouchSurface(track: setTouch)
                        .accessibilityLabel("DS 触控下屏")
                }
            }
    }

    private func fit(_ image: CGImage, inside viewport: CGSize) -> CGSize {
        let scale = max(0, min(viewport.width / CGFloat(image.width), viewport.height / CGFloat(image.height)))
        return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    }
}

@MainActor
private struct IPadCheatsView: View {
    @ObservedObject var runtime: IPadRuntime
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var code = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if !runtime.cheats.isEmpty {
                    Section("已添加") {
                        ForEach(runtime.cheats) { cheat in
                            Toggle(isOn: Binding(
                                get: { runtime.cheats.first { $0.id == cheat.id }?.enabled ?? false },
                                set: { enabled in attempt { try runtime.setCheat(id: cheat.id, enabled: enabled) } }
                            )) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(cheat.title)
                                    Text(cheat.code).font(.system(.footnote, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("删除", role: .destructive) {
                                    attempt { try runtime.removeCheat(id: cheat.id) }
                                }
                            }
                        }
                    }
                }
                Section("添加代码") {
                    TextField("名称", text: $title)
                    TextField("金手指代码", text: $code, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .lineLimit(2...5)
                    Button("添加") {
                        attempt {
                            try runtime.addCheat(title: title, code: code)
                            title = ""
                            code = ""
                        }
                    }
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                }
            }
            .navigationTitle("金手指")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func attempt(_ operation: () throws -> Void) {
        error = nil
        do { try operation() } catch { self.error = error.localizedDescription }
    }
}

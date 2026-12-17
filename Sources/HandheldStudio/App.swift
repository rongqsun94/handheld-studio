import AppKit
import SwiftUI

@main
struct HandheldStudioApp: App {
    @NSApplicationDelegateAdaptor(StudioDelegate.self) private var delegate
    @StateObject private var runtime: Runtime
    private let dsLinkPlayer = DSLinkPlayer.requested()
    private let paths: StudioPaths

    init() {
        let environment = ProcessInfo.processInfo.environment
        let data = environment["HANDHELD_DATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let paths = StudioPaths(data: data)
        self.paths = paths
        _runtime = StateObject(wrappedValue: Runtime(paths: paths))
    }

    var body: some Scene {
        Window(dsLinkPlayer?.windowTitle ?? "Handheld Studio",
               id: dsLinkPlayer.map { "ds-link-\($0.role)" } ?? "studio") {
            Group {
                if let dsLinkPlayer {
                    DSLinkPlayerView(runtime: runtime, player: dsLinkPlayer)
                        .frame(minWidth: 600, minHeight: 510)
                } else {
                    StudioView(paths: paths, runtime: runtime)
                        .frame(minWidth: 820, minHeight: 590)
                }
            }
                .preferredColorScheme(.dark)
                .onAppear { delegate.runtime = runtime }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    runtime.terminate()
                }
                .onDisappear { runtime.terminate() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    runtime.releaseInput()
                }
        }
        .defaultSize(width: dsLinkPlayer == nil ? 1100 : 700, height: dsLinkPlayer == nil ? 730 : 640)
        .defaultPosition(dsLinkPlayer.map { $0.role == 1 ? .leading : .trailing } ?? .center)
        .commands {
            CommandGroup(replacing: .newItem) {
                if dsLinkPlayer == nil {
                    Button("导入游戏…") { NotificationCenter.default.post(name: .studioImport, object: nil) }
                        .keyboardShortcut("o")
                    Button("导入测试游戏") { NotificationCenter.default.post(name: .studioImportSamples, object: nil) }
                }
            }
            CommandMenu("游玩") {
                Button(runtime.paused ? "继续" : "暂停") { runtime.togglePause() }
                    .keyboardShortcut(.space, modifiers: .command)
                    .disabled(runtime.game == nil || !runtime.canPause || runtime.inputReplayMode == .finished)
                if runtime.supportsInputReplay {
                    Button("前进一帧") { runtime.advanceOneFrame() }
                        .keyboardShortcut(.rightArrow, modifiers: .command)
                        .disabled(!runtime.paused || runtime.inputReplayMode == .finished)
                }
                Button("保存即时存档 1") { perform { try runtime.saveSnapshot(1) } }
                    .keyboardShortcut("1", modifiers: [.command, .shift])
                    .disabled(!runtime.supportsSnapshots || runtime.inputReplayMode != .idle)
                Button("读取即时存档 1") { perform { try runtime.loadSnapshot(1) } }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(!runtime.slots.contains { $0.id == 1 } || runtime.inputReplayMode != .idle)
                Divider()
                Button(dsLinkPlayer == nil ? "回到游戏库" : "结束 DS 联机") {
                    if dsLinkPlayer == nil { perform { try runtime.close() } }
                    else { NSApplication.shared.terminate(nil) }
                }
                    .keyboardShortcut(.escape, modifiers: .command)
                    .disabled(runtime.game == nil)
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() }
        catch { runtime.status = error.localizedDescription }
    }
}

@MainActor
private final class StudioDelegate: NSObject, NSApplicationDelegate {
    weak var runtime: Runtime?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let runtime, runtime.recordingState != .idle else { return .terminateNow }
        runtime.stopRecording { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

extension Notification.Name {
    static let studioImport = Notification.Name("HandheldStudioImport")
    static let studioImportSamples = Notification.Name("HandheldStudioImportSamples")
}

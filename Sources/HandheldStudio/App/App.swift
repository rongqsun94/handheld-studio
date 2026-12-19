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
                    DSLinkPlayerView(runtime: runtime, player: dsLinkPlayer, onClose: delegate.endLinkSeat)
                        .frame(minWidth: 600, minHeight: 510)
                } else {
                    StudioView(paths: paths, runtime: runtime)
                        .frame(minWidth: 820, minHeight: 590)
                }
            }
                .preferredColorScheme(.dark)
                .onAppear {
                    delegate.runtime = runtime
                    if let dsLinkPlayer { delegate.monitorLinkOwner(dsLinkPlayer) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    runtime.terminate()
                }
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
                    .disabled(runtime.game == nil || !runtime.canPause || runtime.inputReplayMode == .finished ||
                              runtime.isGameTransitionInProgress || runtime.isSnapshotOperationInProgress)
                if runtime.supportsInputReplay {
                    Button("前进一帧") { runtime.requestFrameStep() }
                        .keyboardShortcut(.rightArrow, modifiers: .command)
                        .disabled(!runtime.canAdvanceOneFrame)
                }
                Button("保存即时存档 1") {
                    runtime.performSnapshotAction(for: runtime.game?.id) { try await runtime.saveSnapshot(1) }
                }
                .keyboardShortcut("1", modifiers: [.command, .shift])
                .disabled(!runtime.supportsSnapshots || runtime.inputReplayMode != .idle ||
                          runtime.isGameTransitionInProgress || runtime.isSnapshotOperationInProgress)
                Button("读取即时存档 1") {
                    runtime.performSnapshotAction(for: runtime.game?.id) { try await runtime.loadSnapshot(1) }
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!runtime.slots.contains { $0.id == 1 } || runtime.inputReplayMode != .idle ||
                          runtime.isGameTransitionInProgress || runtime.isSnapshotOperationInProgress)
                Divider()
                Button(dsLinkPlayer == nil ? "回到游戏库" : "结束 DS 联机") {
                    if dsLinkPlayer == nil {
                        Task { @MainActor in
                            do { try await runtime.closeInBackground() }
                            catch is CancellationError { return }
                            catch { runtime.status = RuntimeAlerts.message(for: error) }
                        }
                    } else {
                        delegate.endLinkSeat()
                    }
                }
                .keyboardShortcut(.escape, modifiers: .command)
                .disabled(runtime.game == nil || runtime.isGameTransitionInProgress || runtime.isSnapshotOperationInProgress)
            }
        }
    }

}

extension Runtime {
    func performSnapshotAction(for gameID: Game.ID?, _ action: @escaping @MainActor () async throws -> Void,
                               onSuccess: @escaping @MainActor () -> Void = {}) {
        guard let gameID, game?.id == gameID, let identity = snapshotSessionIdentity,
              !isGameTransitionInProgress, !isSnapshotOperationInProgress else { return }
        Task { @MainActor in
            guard snapshotSessionIdentity == identity, !isGameTransitionInProgress, !isSnapshotOperationInProgress else { return }
            do {
                try await action()
                if snapshotSessionIdentity == identity { onSuccess() }
            } catch is CancellationError {
                // The session ended while the operation was in progress.
            } catch {
                if snapshotSessionIdentity == identity { status = RuntimeAlerts.message(for: error) }
            }
        }
    }
}

@MainActor
private final class StudioDelegate: NSObject, NSApplicationDelegate {
    private enum LinkSeatTermination { case active, saving, ready }

    weak var runtime: Runtime?
    private var linkOwnerMonitor: Task<Void, Never>?
    private var linkSeatTermination: LinkSeatTermination = .active
    private var finishing = false

    func monitorLinkOwner(_ player: DSLinkPlayer) {
        guard linkOwnerMonitor == nil else { return }
        // The room belongs to the process. SwiftUI can replace the loading view after launch.
        linkOwnerMonitor = Task { [weak self] in
            while self != nil, !player.shouldExit {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
            }
            self?.endLinkSeat()
        }
    }

    func endLinkSeat() {
        guard linkSeatTermination == .active else { return }
        linkSeatTermination = .saving
        Task {
            do { try await runtime?.finishForApplicationTermination() }
            catch { runtime?.status = RuntimeAlerts.message(for: error) }
            linkSeatTermination = .ready
            DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if linkOwnerMonitor != nil {
            if linkSeatTermination == .ready { return .terminateNow }
            // AppKit's nested termination run loop must not wait for work queued by this actor.
            endLinkSeat()
            return .terminateCancel
        }
        if finishing { return .terminateLater }
        guard let runtime, runtime.game != nil || runtime.isGameTransitionInProgress ||
            runtime.isSnapshotOperationInProgress || runtime.recordingState != .idle else { return .terminateNow }
        finishing = true
        Task { @MainActor in
            do {
                try await runtime.finishForApplicationTermination()
                finishing = false
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                runtime.status = RuntimeAlerts.message(for: error)
                finishing = false
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}

extension Notification.Name {
    static let studioImport = Notification.Name("HandheldStudioImport")
    static let studioImportSamples = Notification.Name("HandheldStudioImportSamples")
}

import AppKit
import Darwin
import RetroBridge
import ROMCatalog
import StudioCoreSupport
import SwiftUI

struct DSLinkPlayer: Codable {
    let role: Int
    let game: Game
    let saves: URL
    let system: URL
    let room: URL
    let owner: pid_t
    let downloadPlay: Bool?
    var requiresPreparedSaves: Bool? = nil

    var usesDownloadPlay: Bool { downloadPlay == true }
    var windowTitle: String {
        if usesDownloadPlay { return role == 1 ? "DS 下载游玩 · 主机" : "DS 下载游玩 · 接收端" }
        return "DS 联机 · 玩家 \(role)"
    }

    static func requested() -> Self? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--ds-link-player"), arguments.indices.contains(flag + 1),
              let player = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[flag + 1]))),
              (1...2).contains(player.role), player.game.platform == .ds, player.owner > 1 else { return nil }
        return player
    }

    var ready: URL { room.appending(path: "ready\(role)") }
    var failure: URL { room.appending(path: "error\(role)") }
    var stop: URL { room.appending(path: "stop") }

    func checkInfrared() throws {
        guard !usesDownloadPlay, let identity = ROMInspection.inspect(game.url)?.identity,
              identity.kind == .cartCode,
              ["IPK", "IPG", "IRB", "IRA", "IRE", "IRD"].contains(String(identity.value.prefix(3))) else { return }
        let socket = room.appending(path: "ir\(role).sock")
        var diagnostic = RBDSLaunchDiagnostic()
        guard rb_check_ds_infrared_endpoint(socket.path, &diagnostic) else {
            if let failure = DSNativeLaunchFailure(diagnostic, legacyDiagnostic: "") { throw failure }
            throw StudioError("无法开启 DS 卡带的红外通道。")
        }
    }

    var shouldExit: Bool {
        kill(owner, 0) != 0 || FileManager.default.fileExists(atPath: stop.path) ||
            !FileManager.default.fileExists(atPath: room.path)
    }
}

final class SaveProfileAccess: Sendable {
    private let descriptor: Int32

    init(_ directory: URL) throws {
        let fd = Darwin.open(directory.appending(path: ".link.lock").path,
                             O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StudioError("无法访问存档目录。") }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw StudioError("这份存档正在由另一个会话使用。")
        }
        descriptor = fd
    }

    deinit { Darwin.close(descriptor) }
}

@MainActor
final class DSInfraredSession: ObservableObject {
    @Published private(set) var active = false
    private var room: URL?
    private var clients: [Process] = []
    private var transferAccess: SaveProfileAccess?
    private var preparedLink: DSLinkSaveProfiles.Prepared?

    func start(_ first: Game, _ second: Game, paths: StudioPaths,
               downloadPlay: Bool = false, startFresh: Bool = false,
               linkStart: DSLinkSaveProfiles.Start = .resume,
               confirmSoloSelection: () throws -> Void = {}) async throws {
        guard !active else { throw StudioError("请先结束当前 DS 联机。") }
        _ = try await Task.detached(priority: .userInitiated) {
            try DSAccessoryCores(paths: paths).require(downloadPlay ? .downloadPlay : .link)
        }.value
        try Task.checkCancellation()
        guard !active else { throw StudioError("请先结束当前 DS 联机。") }
        guard [first, second].allSatisfy({ $0.platform == .ds && FileManager.default.isReadableFile(atPath: $0.url.path) }),
              let executable = Bundle.main.executableURL, Bundle.main.bundleURL.pathExtension == "app" else {
            throw StudioError("请在 Handheld Studio 中选择两份可读取的 DS 游戏。")
        }

        let savesForRole: (Int) -> URL
        if downloadPlay {
            guard first.id != second.id else { throw StudioError("请为主机和接收端各选一款游戏。") }
            let images = try paths.dsSystemProfile.selectedImages?.readAvailable() ?? [:]
            guard images.count == DSSystemImages.Kind.allCases.count,
                  let firmware = images[.firmware], [256 * 1024, 512 * 1024].contains(firmware.count),
                  [0xff, 0x20, 0x43, 0x63].contains(firmware[0x1d]) else {
                throw StudioError("请在侧栏的「DS 系统资料」导入原版 DS 或 DS Lite 的两个 BIOS 文件和可启动固件。")
            }
            let files = DSDownloadPlaySaves(paths: paths, host: first, source: second)
            transferAccess = try files.prepare(startFresh: startFresh)
            savesForRole = files.role
        } else {
            let prepared = try DSLinkSaveProfiles(paths: paths, first: first, second: second)
                .prepare(linkStart, confirmSoloSelection: confirmSoloSelection)
            preparedLink = prepared
            savesForRole = prepared.role
        }
        active = true
        do {
            var template = Array("/tmp/hhs-ds-XXXXXX".utf8CString)
            guard let directory = template.withUnsafeMutableBufferPointer({ buffer in
                mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
            }) else { throw StudioError("无法建立 DS 联机通道。") }
            let room = URL(fileURLWithPath: directory, isDirectory: true)
            self.room = room
            var players: [DSLinkPlayer] = []
            for (index, original) in [first, second].enumerated() {
                let role = index + 1
                var game = original
                game.slot2 = nil
                let saves = savesForRole(role)
                let system = try paths.dsSystemProfile.workingDirectory(
                    in: saves.appending(path: "System", directoryHint: .isDirectory), language: game.dsFirmwareLanguage)
                let player = DSLinkPlayer(role: role, game: game, saves: saves, system: system, room: room,
                                          owner: getpid(), downloadPlay: downloadPlay,
                                          requiresPreparedSaves: preparedLink?.requiresPreparedSaves)
                players.append(player)
                let manifest = room.appending(path: "player\(role).json")
                try JSONEncoder().encode(player).write(to: manifest, options: .atomic)

                let client = Process()
                client.executableURL = executable
                client.arguments = ["--ds-link-player", manifest.path]
                client.standardInput = FileHandle.nullDevice
                client.standardOutput = FileHandle.nullDevice
                client.standardError = FileHandle.nullDevice
                var environment = ProcessInfo.processInfo.environment
                environment["HANDHELD_DS_PLAYER"] = String(role)
                environment["HANDHELD_DS_IR_LOCAL"] = room.appending(path: "ir\(role).sock").path
                environment["HANDHELD_DS_IR_PEER"] = room.appending(path: "ir\(3 - role).sock").path
                environment["HANDHELD_DS_WIFI_LOCAL"] = room.appending(path: "wifi\(role).sock").path
                environment["HANDHELD_DS_WIFI_PEER"] = room.appending(path: "wifi\(3 - role).sock").path
                client.environment = environment
                try client.run()
                clients.append(client)
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(20)
            while !players.allSatisfy({ FileManager.default.fileExists(atPath: $0.ready.path) }) {
                for player in players {
                    if let failure = try? String(contentsOf: player.failure, encoding: .utf8) {
                        throw StudioError("玩家 \(player.role) 启动失败。\(failure)")
                    }
                }
                guard clock.now < deadline, clients.allSatisfy(\.isRunning), !players[0].shouldExit else {
                    throw StudioError("DS 联机窗口未能启动。")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard clients.allSatisfy(\.isRunning), !players[0].shouldExit else {
                throw StudioError("DS 联机窗口未能启动。")
            }
            if let preparedLink {
                let sizes = try players.map { player in
                    let value = try String(contentsOf: player.ready, encoding: .utf8)
                    guard let size = Int(value), size >= 0 else {
                        throw StudioError("无法确认玩家 \(player.role) 的卡带存档大小。")
                    }
                    return size
                }
                try preparedLink.commit(saveSizes: sizes)
            }
            watchClients()
            _ = clients.first.flatMap { NSRunningApplication(processIdentifier: $0.processIdentifier) }?.activate(options: [])
        } catch {
            close()
            watchClients()
            throw error
        }
    }

    func close(terminating: Bool = false) {
        guard let room else { return }
        try? Data().write(to: room.appending(path: "stop"), options: .atomic)
        if terminating { try? FileManager.default.removeItem(at: room) }
    }

    private func watchClients() {
        Task { [self] in
            while clients.contains(where: \.isRunning) {
                if clients.contains(where: { !$0.isRunning }) { close() }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let room { try? FileManager.default.removeItem(at: room) }
            clients.removeAll()
            room = nil
            preparedLink?.discard()
            preparedLink = nil
            transferAccess = nil
            active = false
        }
    }
}

@MainActor
struct DSLinkPlayerView: View {
    @ObservedObject var runtime: Runtime
    let player: DSLinkPlayer
    let onClose: () -> Void
    @State private var profileAccess: SaveProfileAccess?
    @State private var launchError: String?

    var body: some View {
        ZStack {
            if let game = runtime.game {
                PlayerView(runtime: runtime, game: game, onClose: onClose)
            } else if let launchError {
                ContentUnavailableView(launchError, systemImage: "exclamationmark.triangle")
            } else {
                ProgressView("正在启动玩家 \(player.role)…")
            }
        }
        .task {
            do {
                guard !player.shouldExit else { onClose(); return }
                profileAccess = try SaveProfileAccess(player.saves)
                try await runtime.openInBackground(player.game, dsLink: player)
                try Task.checkCancellation()
                guard !player.shouldExit else { onClose(); return }
                try player.checkInfrared()
                try Data(String(runtime.dsLinkBatterySize).utf8).write(to: player.ready, options: .atomic)
            } catch is CancellationError {
                if player.shouldExit { onClose() }
                return
            } catch {
                let message = RuntimeAlerts.message(for: error)
                launchError = message
                try? Data(message.utf8).write(to: player.failure, options: .atomic)
            }
        }
    }
}


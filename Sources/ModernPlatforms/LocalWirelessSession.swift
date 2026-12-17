import AppKit
import Combine
import Darwin
import Foundation
import OSLog

@MainActor
public final class LocalWirelessSession: ObservableObject {
    public enum Console: String, Identifiable, Sendable {
        case threeDS, switchConsole, switchRyubing

        public var id: Self { self }
        public var name: String {
            switch self {
            case .threeDS: "3DS"
            case .switchConsole: "Switch"
            case .switchRyubing: "Ryubing"
            }
        }
        public var engine: ModernEngine {
            switch self {
            case .threeDS: .azahar
            case .switchConsole: .eden
            case .switchRyubing: .ryubing
            }
        }
        fileprivate var profileName: String { self == .threeDS ? "azahar-emu" : "eden" }
        fileprivate var journalPrefix: String { engine.rawValue }
    }

    public struct Connection: Equatable, Sendable {
        public let roomName: String
        public let port: UInt16
        public let password: String
        public fileprivate(set) var updateLabels: [String?] = []
        public var host: String { "127.0.0.1" }
        public var address: String { "\(host):\(port)" }
    }

    public static func isAvailable(on console: Console, using application: URL? = nil) -> Bool {
        guard roomHelper(for: console) != nil else { return false }
        switch console {
        case .threeDS: return true
        case .switchConsole: return edenCompanion() != nil
        case .switchRyubing: return ModernLauncher.installedApplication(for: .ryubing, override: application) != nil
        }
    }

    @Published public private(set) var connection: Connection?

    private static var owners: [Console: LocalWirelessSession] = [:]

    static func isInUse(on console: Console) -> Bool { owners[console] != nil }
    private var cancelled = false
    private var room: RoomProcess?
    private var profileLease: ProfileLease?
    private var edenContentSession: EdenWirelessContentSession?
    private var ryubingContentSession: RyubingWirelessContentSession?
    private var clients: [NSRunningApplication] = []
    private var monitor: Task<Void, Never>?

    public let console: Console

    public init(console: Console) { self.console = console }

    public func start(_ first: URL, _ second: URL, profileRoot: URL, using application: URL? = nil,
                      threeDSUpdates: ThreeDSWirelessUpdates? = nil, edenContent: EdenWirelessContent? = nil,
                      ryubingHomebrewProfile: URL? = nil, ryubingContent: RyubingWirelessContent? = nil) async throws {
        guard Self.owners[console] == nil else { throw LinkError.alreadyRunning }
        if console != .threeDS, let operation = ModernLauncher.switchProfileWrite { throw operation }
        if console == .threeDS && ModernLauncher.azaharUpdateInProgress {
            throw ModernLaunchError.azaharUpdateInProgress
        }
        let games = [first, second]
        let arguments = try games.map { try ModernLauncher.launchArguments(for: $0, engine: console.engine) }
        let accessed = games.filter { $0.startAccessingSecurityScopedResource() }
        defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
        for game in games {
            guard game.isFileURL,
                  (try? game.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  FileManager.default.isReadableFile(atPath: game.path) else {
                throw ModernLaunchError.fileNotReadable(game)
            }
        }
        let selectedApplication = console == .switchConsole
            ? Self.edenCompanion()
            : ModernLauncher.installedApplication(for: console.engine, override: application)
        guard let application = selectedApplication else { throw LinkError.engineMissing(console) }
        guard let helper = Self.roomHelper(for: console) else { throw LinkError.helperMissing(console) }
        guard profileRoot.isFileURL else { throw LinkError.invalidProfiles }

        Self.owners[console] = self
        cancelled = false
        do {
            let launchApplication = console == .threeDS
                ? try await Task.detached { try AzaharCompatibility.applicationForLaunch(application) }.value
                : application
            try Task.checkCancellation()
            if cancelled { throw CancellationError() }
            guard let executable = ModernLauncher.executable(in: launchApplication, for: console.engine) else {
                throw LinkError.engineMissing(console)
            }
            // A portable user folder takes precedence over isolated XDG profiles.
            let portableDirectory = launchApplication.resolvingSymlinksInPath().deletingLastPathComponent()
                .appending(path: "user", directoryHint: .isDirectory)
            guard !FileManager.default.fileExists(atPath: portableDirectory.path) else {
                throw LinkError.portableProfiles(console, portableDirectory)
            }
            let root = profileRoot.resolvingSymlinksInPath().standardizedFileURL
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let lease = try ProfileLease(root: root, prefix: console.journalPrefix)
            profileLease = lease
            let playerNames = ["Player 1", "Player 2"]
            let playerEnvironments = console == .switchRyubing ? [[:], [:]]
                : try playerNames.map { try profileEnvironment(root: root, directory: $0) }
            var environments = playerEnvironments
            let updateLabels: [String?]
            if console == .threeDS {
                let playerProfiles = playerNames.map { root.appending(path: $0, directoryHint: .isDirectory) }
                if let threeDSUpdates {
                    updateLabels = try await Task.detached {
                        try threeDSUpdates.prepare(firstProfile: playerProfiles[0], secondProfile: playerProfiles[1])
                    }.value
                    try Task.checkCancellation()
                    if cancelled { throw CancellationError() }
                } else {
                    for profile in playerProfiles { _ = try AzaharSDCard.wireless(profile: profile) }
                    updateLabels = []
                }
            } else if console == .switchConsole {
                let selection = edenContent ?? EdenWirelessContent(first: nil, second: nil)
                let prepared = try await Task.detached {
                    try selection.prepare(games: games, environments: playerEnvironments, application: application)
                }.value
                edenContentSession = prepared
                environments = prepared.environments
                updateLabels = edenContent == nil ? [] : prepared.labels
                try Task.checkCancellation()
                if cancelled { throw CancellationError() }
            } else {
                updateLabels = []
            }
            let roomEnvironment = console == .switchConsole
                ? try profileEnvironment(root: root, directory: "Room") : environments[0]
            var details = try await startRoom(using: helper, engine: executable, in: root, with: roomEnvironment)
            details.updateLabels = updateLabels
            let launchArguments: [[String]]
            let logs: [URL?]
            if console == .switchRyubing {
                let passphrase = details.password
                let (profiles, preparedContent) = try await Task.detached {
                    let profiles = try RyubingWirelessProfiles.prepare(games: games, root: root, application: application,
                                                                      passphrase: passphrase, ryubingHomebrewProfile: ryubingHomebrewProfile)
                    let content = try RyubingWirelessProfiles.prepareContent(games: games, players: profiles, root: root,
                                                                             application: application, following: ryubingContent,
                                                                             ryubingHomebrewProfile: ryubingHomebrewProfile)
                    return (profiles, content)
                }.value
                ryubingContentSession = preparedContent
                details.updateLabels = preparedContent?.labels ?? []
                launchArguments = zip(games, profiles).map { game, profile in
                    // The windowed Ryubing frontend supports LDN. Its headless frontend disables it.
                    ["--root-data-dir", profile.path, game.standardizedFileURL.path]
                }
                logs = profiles.map { $0.appending(path: "Studio-session.log") }
            } else {
                launchArguments = arguments
                logs = Array(repeating: nil, count: arguments.count)
            }
            for (index, gameArguments) in launchArguments.enumerated() {
                try checkStartup()
                try await launchClient(at: launchApplication, executable: executable,
                                       arguments: gameArguments, environment: environments[index], sessionLog: logs[index])
                try lease.record(clients)
            }
            try await Task.sleep(for: .milliseconds(250))
            try checkStartup()
            connection = details
            watchClients()
        } catch {
            stopRoom()
            for client in clients where !client.isTerminated {
                client.terminate()
            }
            finishOrWatchClients()
            throw error
        }
    }

    public func close() {
        cancelled = true
        stopRoom()
    }

    private static func roomHelper(for console: Console) -> URL? {
        let name: String
        switch console {
        case .threeDS: name = "azahar-local-room"
        case .switchConsole: name = "EdenRoomHost"
        case .switchRyubing: name = "ryubing-ldn"
        }
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(name)")
        return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
    }

    static func edenCompanion(in studioBundle: URL = Bundle.main.bundleURL,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              host: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL? {
        let candidates: [URL]
        if let override = environment["HANDHELD_STUDIO_EDEN_LINK_APP"], !override.isEmpty {
            candidates = [URL(fileURLWithPath: override)]
        } else {
            candidates = BundledEngineCache.engineFolders(in: studioBundle).map {
                $0.appending(path: "Eden Local.app", directoryHint: .isDirectory)
            }
        }
        let hostVersion = (host.majorVersion, host.minorVersion, host.patchVersion)
        return candidates.lazy.compactMap { bundle in
            if let minimum = Bundle(url: bundle)?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String {
                let version = minimum.split(separator: ".").compactMap { Int($0) }
                if let major = version.first {
                    let required = (major, version.dropFirst().first ?? 0, version.dropFirst(2).first ?? 0)
                    guard hostVersion >= required else { return nil }
                }
            }
            return ModernLauncher.installedApplication(for: .eden, override: bundle)
        }.first
    }

    private func profileEnvironment(root: URL, directory: String) throws -> [String: String] {
        let parent = root.appending(path: directory, directoryHint: .isDirectory)
        try createProfileDirectory(parent)
        let directories = ["XDG_DATA_HOME": "data", "XDG_CONFIG_HOME": "config", "XDG_CACHE_HOME": "cache"]
        var environment: [String: String] = [:]
        for (key, name) in directories {
            let directory = parent.appending(path: name, directoryHint: .isDirectory)
            try createProfileDirectory(directory)
            try createProfileDirectory(directory.appending(path: console.profileName, directoryHint: .isDirectory))
            environment[key] = directory.path
        }
        return environment
    }

    private func createProfileDirectory(_ directory: URL) throws {
        let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path,
              values?.isSymbolicLink != true else {
            throw LinkError.invalidProfiles
        }
        if values?.isDirectory != true {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
    }

    private func startRoom(using helper: URL, engine: URL, in root: URL, with environment: [String: String]) async throws -> Connection {
        let roomName = "Handheld Studio Local"
        for _ in 0..<(console == .switchRyubing ? 1 : 4) {
            let port: UInt16 = console == .switchRyubing ? 30456 : .random(in: 49152...65535)
            let details = Connection(roomName: roomName, port: port,
                                     password: UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20).lowercased())
            let common = ["--room-name", roomName, "--port", String(details.port), "--password", details.password]
            let arguments: [String]
            var roomEnvironment = environment
            switch console {
            case .threeDS:
                arguments = common + ["--preferred-app", "Nintendo 3DS", "--max_members", "2", "--log-file", "handheld-studio-room.log"]
            case .switchConsole:
                arguments = [engine.path, "--room"] + common + ["--bind-address", details.host, "--preferred-game",
                                                                 "Nintendo Switch", "--max-members", "2"]
            case .switchRyubing:
                arguments = []
                roomEnvironment["LDN_HOST"] = details.host
                roomEnvironment["LDN_PORT"] = String(details.port)
            }
            let process = try RoomProcess(
                executable: helper, profileRoot: root, environment: roomEnvironment,
                arguments: arguments
            )
            room = process
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(console == .switchRyubing ? 12 : 2)
            var output = Data()
            repeat {
                try Task.checkCancellation()
                if cancelled { throw CancellationError() }
                output.append(process.readOutput())
                let message = String(decoding: output, as: UTF8.self)
                if process.isRunning && message.contains("Room is open.") {
                    return details
                }
                if !process.isRunning || message.contains("Failed to create room") { break }
                try await Task.sleep(for: .milliseconds(25))
            } while clock.now < deadline
            stopRoom()
        }
        if console == .switchRyubing { throw LinkError.ryubingRelayFailed }
        throw LinkError.roomFailed
    }

    private func launchClient(at application: URL, executable: URL, arguments: [String],
                              environment: [String: String], sessionLog: URL?) async throws {
        if console != .threeDS {
            let protected = ModernLauncher.protectedArguments(arguments, for: console.engine, application: application)
            try await launchSwitchClient(executable: executable, arguments: protected,
                                         environment: environment, sessionLog: sessionLog)
            return
        }
        let workspace = NSWorkspace.shared
        let existing = Set(workspace.runningApplications.map(\.processIdentifier))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.environment = environment
        configuration.createsNewApplicationInstance = true
        configuration.allowsRunningApplicationSubstitution = false
        let client = try await workspace.openApplication(at: application, configuration: configuration)
        guard client.processIdentifier > 0, !existing.contains(client.processIdentifier),
              client.bundleURL?.resolvingSymlinksInPath().path == application.resolvingSymlinksInPath().path else {
            throw LinkError.invalidInstance
        }
        clients.append(client)
    }

    private func launchSwitchClient(executable: URL, arguments: [String], environment: [String: String],
                                    sessionLog: URL?) async throws {
        // Launch the exact binary with the selected profile, even when a different game window is open.
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        process.arguments = arguments
        var isolated = ProcessInfo.processInfo.environment.merging(environment) { _, profile in profile }
        if console == .switchConsole { isolated["HANDHELD_STUDIO_ISOLATED_PROFILE"] = "1" }
        process.environment = isolated
        process.standardInput = FileHandle.nullDevice
        let output: FileHandle
        if let sessionLog {
            try Data().write(to: sessionLog, options: .atomic)
            output = try FileHandle(forWritingTo: sessionLog)
        } else {
            output = FileHandle.nullDevice
        }
        process.standardOutput = output
        process.standardError = output
        try process.run()
        do {
            let expected = executable.resolvingSymlinksInPath().path
            for _ in 0..<100 where process.isRunning {
                try checkStartup()
                if let client = NSRunningApplication(processIdentifier: process.processIdentifier),
                   client.executableURL?.resolvingSymlinksInPath().path == expected {
                    clients.append(client)
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw LinkError.invalidInstance
        } catch {
            // Stop an unregistered child before letting another session open these profiles.
            if process.isRunning {
                process.terminate()
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(2)
                while process.isRunning && clock.now < deadline {
                    try? await clock.sleep(until: min(clock.now + .milliseconds(50), deadline))
                    if Task.isCancelled { break }
                }
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
            }
            throw error
        }
    }

    private func checkStartup() throws {
        try Task.checkCancellation()
        if cancelled { throw CancellationError() }
        guard room?.isRunning == true else { throw LinkError.roomFailed }
        guard clients.allSatisfy({ !$0.isTerminated }) else { throw LinkError.clientExited }
    }

    private func stopRoom() {
        room?.close()
        room = nil
        connection = nil
    }

    private func finishOrWatchClients() {
        if clients.allSatisfy(\.isTerminated) {
            releaseProfiles()
        } else {
            watchClients()
        }
    }

    private func watchClients() {
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                if self.clients.allSatisfy(\.isTerminated) {
                    self.stopRoom()
                    self.releaseProfiles()
                    self.monitor = nil
                    return
                }
                if self.console == .switchRyubing {
                    if !self.cancelled && (self.room?.isRunning == false || self.clients.contains(where: \.isTerminated)) {
                        self.close()
                    }
                } else if self.room?.isRunning == false {
                    self.stopRoom()
                }
                _ = self.room?.readOutput()
            }
        }
    }

    private func releaseProfiles() {
        if clients.isEmpty { edenContentSession?.discard() }
        else { edenContentSession?.finish(startedPlayers: Set(clients.indices)) }
        edenContentSession = nil
        do {
            try ryubingContentSession?.restore()
        } catch {
            Logger(subsystem: "HandheldStudio", category: "RyubingWireless")
                .error("Could not restore Ryubing player content settings: \(error.localizedDescription, privacy: .private)")
        }
        ryubingContentSession = nil
        clients.removeAll()
        profileLease?.clear()
        profileLease = nil
        Self.owners[console] = nil
    }

    public nonisolated static func withIdleSwitchProfiles<Value>(
        _ profiles: [(root: URL, console: Console)], perform operation: () throws -> Value
    ) throws -> Value {
        guard !profiles.contains(where: { $0.console == .threeDS }) else { throw LinkError.invalidProfiles }
        return try withIdleProfiles(profiles, perform: operation)
    }

    public nonisolated static func withIdleThreeDSProfiles<Value>(
        _ roots: [URL], perform operation: () throws -> Value
    ) throws -> Value {
        try withIdleProfiles(roots.map { (root: $0, console: .threeDS) }, perform: operation)
    }

    private nonisolated static func withIdleProfiles<Value>(
        _ profiles: [(root: URL, console: Console)], perform operation: () throws -> Value
    ) throws -> Value {
        var roots: [String: Console] = [:]
        for (root, console) in profiles {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard root.isFileURL, values.isDirectory == true, values.isSymbolicLink != true,
                  root.standardizedFileURL.path == root.resolvingSymlinksInPath().path,
                  roots[root.path].map({ $0 == console }) != false else { throw LinkError.invalidProfiles }
            roots[root.path] = console
        }
        let leases = try roots.sorted(by: { $0.key < $1.key }).map { path, console in
            try ProfileLease(root: URL(fileURLWithPath: path, isDirectory: true), prefix: console.journalPrefix)
        }
        return try withExtendedLifetime(leases) { try operation() }
    }

    private final class ProfileLease {
        private struct Client: Codable {
            let pid: pid_t
            let launchDate: Date?
            let bundlePath: String

            var isRunning: Bool {
                guard pid > 0, let application = NSRunningApplication(processIdentifier: pid),
                      !application.isTerminated,
                      application.bundleURL?.resolvingSymlinksInPath().path == bundlePath else { return false }
                // A matching bundle with missing launch metadata may still hold the saves.
                guard let launchDate, let actualDate = application.launchDate else { return true }
                return launchDate == actualDate
            }
        }

        private let descriptor: Int32
        private let clientsFile: URL

        init(root: URL, prefix: String) throws {
            let lock = root.appending(path: ".\(prefix)-profile.lock")
            let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw LinkError.invalidProfiles }
            let clientsFile = root.appending(path: ".\(prefix)-clients.json")
            do {
                var metadata = stat()
                guard fstat(fd, &metadata) == 0,
                      metadata.st_mode & S_IFMT == S_IFREG else { throw LinkError.invalidProfiles }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                    throw errno == EWOULDBLOCK ? LinkError.alreadyRunning : LinkError.invalidProfiles
                }
                if FileManager.default.fileExists(atPath: clientsFile.path) {
                    let attributes = try clientsFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
                        throw LinkError.invalidProfiles
                    }
                    let records = try JSONDecoder().decode([Client].self, from: Data(contentsOf: clientsFile))
                    guard !records.contains(where: \.isRunning) else { throw LinkError.alreadyRunning }
                    try FileManager.default.removeItem(at: clientsFile)
                }
            } catch {
                Darwin.close(fd)
                throw error
            }
            descriptor = fd
            self.clientsFile = clientsFile
        }

        deinit { Darwin.close(descriptor) }

        func record(_ applications: [NSRunningApplication]) throws {
            let clients = try applications.map { application in
                guard let path = application.bundleURL?.resolvingSymlinksInPath().path else {
                    throw LinkError.invalidInstance
                }
                return Client(pid: application.processIdentifier, launchDate: application.launchDate, bundlePath: path)
            }
            try JSONEncoder().encode(clients).write(to: clientsFile, options: .atomic)
        }

        func clear() {
            try? FileManager.default.removeItem(at: clientsFile)
        }
    }

    private enum LinkError: LocalizedError {
        case alreadyRunning, invalidProfiles, roomFailed, ryubingRelayFailed, invalidInstance, clientExited
        case helperMissing(Console)
        case engineMissing(Console)
        case portableProfiles(Console, URL)

        var errorDescription: String? {
            switch self {
            case .alreadyRunning: "这份联机存档正在使用。请先关闭之前启动的模拟器窗口。"
            case .helperMissing(let console): "此安装包缺少 \(console.name) 本机房间组件。"
            case .engineMissing(let console): "\(console.name) 联机需要对应的模拟器。"
            case .invalidProfiles: "无法为两位玩家建立独立的联机存档目录。"
            case .roomFailed: "无法启动本机房间。"
            case .ryubingRelayFailed: "无法在 127.0.0.1:30456 启动 Ryubing 房间。请检查该端口是否已被占用。"
            case .invalidInstance: "模拟器没有启动独立的游戏窗口。"
            case .clientExited: "模拟器启动后立即退出。请检查模拟器的提示。"
            case .portableProfiles(let console, let url):
                "\(console.engine.name) 会优先使用旁边的便携目录「\(url.path)」。请使用旁边没有 user 文件夹的应用副本，以便为两位玩家独立保存。"
            }
        }
    }

    private struct RoomProcess {
        let process: Process
        let input: FileHandle
        let output: FileHandle

        var isRunning: Bool { process.isRunning }

        init(executable: URL, profileRoot: URL, environment: [String: String], arguments: [String]) throws {
            let inputPipe = Pipe()
            let outputPipe = Pipe()
            input = inputPipe.fileHandleForWriting
            output = outputPipe.fileHandleForReading
            let descriptor = output.fileDescriptor
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw LinkError.roomFailed }

            process = Process()
            process.executableURL = executable
            process.currentDirectoryURL = profileRoot
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, profile in profile }
            process.arguments = arguments
            process.standardInput = inputPipe
            process.standardOutput = outputPipe
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func readOutput() -> Data {
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = bytes.withUnsafeMutableBytes { Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count) }
            return count > 0 ? Data(bytes.prefix(count)) : Data()
        }

        func close() {
            // The bundled helper shuts down its own room when the parent closes stdin.
            try? input.close()
        }
    }
}

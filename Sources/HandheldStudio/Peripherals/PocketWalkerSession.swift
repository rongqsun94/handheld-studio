import AppKit
import Darwin
import ROMCatalog
import SwiftUI

struct PocketWalkerImages: Sendable {
    let directory: URL
    var firmware: URL { directory.appending(path: "Firmware.bin") }
    var eeprom: URL { directory.appending(path: "EEPROM.bin") }
    var installed: Bool { Self.hasSize(firmware, 48 * 1024) && Self.hasSize(eeprom, 64 * 1024) }

    func install(firmware sourceFirmware: URL, eeprom sourceEEPROM: URL) throws {
        let files = FileManager.default
        let parent = directory.deletingLastPathComponent()
        let stage = parent.appending(path: ".pokewalker-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        let working = Self(directory: stage)
        for (source, target, size) in [(sourceFirmware, working.firmware, 48 * 1024), (sourceEEPROM, working.eeprom, 64 * 1024)] {
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            guard Self.hasSize(source, size) else { throw StudioError("请选择 \(size / 1024) KiB 的原机备份文件。") }
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: size + 1), data.count == size else {
                throw StudioError("无法读取完整的计步器备份。")
            }
            try data.write(to: target, options: .withoutOverwriting)
        }
        guard renamex_np(stage.path, directory.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw StudioError("这款游戏已有配件资料。请使用原有的工作副本。") }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func hasSize(_ url: URL, _ size: Int) -> Bool {
        var metadata = stat()
        return url.isFileURL && stat(url.path, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFREG &&
            metadata.st_size == size
    }
}

struct PocketWalkerConnection {
    let directory: URL
    var cartridge: URL { directory.appending(path: "cart.sock") }
    var accessory: URL { directory.appending(path: "walker.sock") }

    static func make() throws -> Self {
        var template = Array("/tmp/hhs-pw-XXXXXX".utf8CString)
        guard let path = template.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }) else { throw StudioError("无法建立 Pokéwalker 红外通道。") }
        return Self(directory: URL(fileURLWithPath: path, isDirectory: true))
    }

    func withCartridge<T>(_ start: () throws -> T) throws -> T {
        let variables = [("HANDHELD_DS_IR_LOCAL", cartridge.path), ("HANDHELD_DS_IR_PEER", accessory.path)]
        let previous = variables.map { (key, _) in (key, getenv(key).map { String(cString: $0) }) }
        defer {
            for (key, value) in previous {
                if let value { setenv(key, value, 1) }
                else { unsetenv(key) }
            }
        }
        for (key, value) in variables {
            guard setenv(key, value, 1) == 0 else { throw StudioError("无法配置 Pokéwalker 红外通道。") }
        }
        return try start()
    }

    var cartridgeReady: Bool { Self.isSocket(cartridge) }
    var accessoryReady: Bool { Self.isSocket(accessory) }

    private static func isSocket(_ url: URL) -> Bool {
        var attributes = stat()
        return lstat(url.path, &attributes) == 0 && attributes.st_mode & S_IFMT == S_IFSOCK
    }
}

@MainActor
final class PocketWalkerSession: ObservableObject {
    enum ButtonKey: UInt8 {
        case left = 108, middle = 109, right = 114
    }

    @Published private(set) var image: CGImage?
    @Published private(set) var error: String?
    @Published private(set) var running = false
    private var child: Process?
    private var control: FileHandle?
    private var reader: DispatchSourceRead?
    private var frames = Data()
    private var connection: PocketWalkerConnection?
    private var profileAccess: SaveProfileAccess?
    private var stopping = false

    nonisolated static func supports(_ game: Game) -> Bool {
        guard game.platform == .ds, let code = ROMInspection.inspect(game.url)?.identity,
              code.kind == .cartCode else { return false }
        return code.value.hasPrefix("IPK") || code.value.hasPrefix("IPG")
    }

    nonisolated static var helper: URL? {
        let tool = Bundle.main.bundleURL.appending(path: "Contents/Helpers/pocketwalker-host")
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    func start(images: PocketWalkerImages) async throws -> PocketWalkerConnection {
        guard child == nil else { throw StudioError("请先结束当前的 Pokéwalker 会话。") }
        guard let helper = Self.helper, images.installed else {
            throw StudioError("需要 Pokéwalker 模拟核心及完整的固件和 EEPROM 备份。")
        }
        let access = try SaveProfileAccess(images.directory)
        let connection = try PocketWalkerConnection.make()
        let errors = connection.directory.appending(path: "stderr.log")
        let input = Pipe()
        let output = Pipe()
        let process = Process()
        do {
            try Data().write(to: errors, options: .withoutOverwriting)
            let log = try FileHandle(forWritingTo: errors)
            defer { try? log.close() }
            let writing = input.fileHandleForWriting.fileDescriptor
            let reading = output.fileHandleForReading.fileDescriptor
            guard fcntl(writing, F_SETNOSIGPIPE, 1) == 0, fcntl(reading, F_SETFL, O_NONBLOCK) == 0 else {
                throw StudioError("无法建立 Pokéwalker 控制通道。")
            }
            process.executableURL = helper
            process.arguments = [images.firmware.path, images.eeprom.path, connection.accessory.path, connection.cartridge.path]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = log
            process.terminationHandler = { [weak self] ended in
                Task { @MainActor in self?.didExit(ended, errors: errors) }
            }
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: connection.directory)
            throw error
        }

        self.connection = connection
        child = process
        profileAccess = access
        control = input.fileHandleForWriting
        error = nil
        image = nil
        stopping = false
        running = true
        let handle = output.fileHandleForReading
        let reader = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: .main)
        reader.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readFrames(handle.fileDescriptor) }
        }
        reader.setCancelHandler { try? handle.close() }
        self.reader = reader
        reader.resume()

        do {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            while !connection.accessoryReady {
                guard process.isRunning, clock.now < deadline else {
                    throw StudioError(error ?? Self.failure(in: errors))
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            return connection
        } catch {
            close()
            throw error
        }
    }

    func setButton(_ button: ButtonKey, pressed: Bool) {
        send(pressed ? button.rawValue : button.rawValue - 32)
    }

    func tap(_ button: ButtonKey) {
        guard let child else { return }
        setButton(button, pressed: true)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.child === child else { return }
            self.setButton(button, pressed: false)
        }
    }

    func step() { send(115) }

    func close(terminating: Bool = false) {
        if child != nil, !stopping {
            stopping = true
            send(113)
            try? control?.close()
            control = nil
        }
        if terminating, let connection { try? FileManager.default.removeItem(at: connection.directory) }
    }

    private func send(_ byte: UInt8) {
        try? control?.write(contentsOf: Data([byte]))
    }

    private func readFrames(_ descriptor: Int32) {
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        if count == 0 { reader?.cancel(); reader = nil }
        guard count > 0 else { return }
        frames.append(contentsOf: bytes.prefix(count))
        let size = 96 * 64
        var pixels: Data?
        while frames.count > size {
            guard frames.first == 0x46 else {
                error = "计步器画面数据无法读取。"
                close()
                frames.removeAll()
                return
            }
            pixels = Data(frames.dropFirst().prefix(size))
            frames.removeFirst(size + 1)
        }
        if let pixels, let provider = CGDataProvider(data: pixels as CFData) {
            image = CGImage(width: 96, height: 64, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 96,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    private func didExit(_ ended: Process, errors: URL) {
        guard child === ended else { return }
        if !stopping || ended.terminationStatus != 0 { error = Self.failure(in: errors) }
        reader?.cancel()
        reader = nil
        try? control?.close()
        control = nil
        if let connection { try? FileManager.default.removeItem(at: connection.directory) }
        connection = nil
        profileAccess = nil
        child = nil
        frames.removeAll()
        running = false
    }

    private static func failure(in log: URL) -> String {
        let fallback = "Pokéwalker 模拟核心已退出。"
        guard let handle = try? FileHandle(forReadingFrom: log) else { return fallback }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 4096), let message = String(data: bytes, encoding: .utf8),
              let last = message.split(whereSeparator: \.isNewline).last else { return fallback }
        return "\(fallback) \(last.prefix(240))"
    }
}

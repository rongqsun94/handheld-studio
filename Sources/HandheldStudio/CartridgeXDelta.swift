import Darwin
import Foundation
import ROMCatalog

enum CartridgeXDelta {
    static func apply(source: URL, patch: URL, output: URL, maximumOutputSize: Int) throws {
        try Task.checkCancellation()
        guard source.isFileURL, patch.isFileURL, output.isFileURL, maximumOutputSize > 0 else {
            throw StudioError("无法打开 xdelta 补丁或游戏文件。")
        }

        let process = Process()
        process.executableURL = try executable()
        process.arguments = ["-d", "-c", "-D", "-R", "-s", source.path, patch.path]
        // xdelta accepts implicit options from XDELTA. Use only the arguments above.
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        let decoded = Pipe()
        let diagnostics = Pipe()
        process.standardOutput = decoded
        process.standardError = diagnostics

        let fd = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ioError() }
        let target = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var succeeded = false
        defer {
            try? target.close()
            if !succeeded { try? FileManager.default.removeItem(at: output) }
        }

        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        // A launch may close these ends automatically. The parent never writes to them.
        try? decoded.fileHandleForWriting.close()
        try? diagnostics.fileHandleForWriting.close()
        try drain(process, decoded: decoded.fileHandleForReading, diagnostics: diagnostics.fileHandleForReading,
                  into: target, maximumOutputSize: maximumOutputSize)
        try target.close()
        succeeded = true
    }

    private static func executable() throws -> URL {
        let bundle = Bundle.main.bundleURL
        let helper: URL
        if bundle.pathExtension == "app" {
            helper = bundle.appending(path: "Contents/Helpers/xdelta3")
        } else {
            helper = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appending(path: ".build/xdelta3/\(ROMPlatform.coreArchitecture)/xdelta3")
        }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw StudioError("找不到 xdelta 补丁解码器。")
        }
        return helper
    }

    private static func drain(_ process: Process, decoded: FileHandle, diagnostics: FileHandle,
                              into target: FileHandle, maximumOutputSize: Int) throws {
        var watched = [decoded, diagnostics].map {
            pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        var message = Data()
        var outputSize = 0
        while watched.contains(where: { $0.fd >= 0 }) || process.isRunning {
            try Task.checkCancellation()
            let result = poll(&watched, nfds_t(watched.count), 100)
            if result < 0 && errno == EINTR { continue }
            guard result >= 0 else { throw ioError() }
            guard result > 0 else { continue }
            for index in watched.indices where watched[index].revents != 0 {
                let descriptor = watched[index].fd
                let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw ioError() }
                if count == 0 {
                    watched[index].fd = -1
                } else if index == 0 {
                    guard count <= maximumOutputSize - outputSize else {
                        throw StudioError("xdelta 解码后的游戏文件超过此平台的容量上限。")
                    }
                    try target.write(contentsOf: Data(buffer.prefix(count)))
                    outputSize += count
                } else {
                    message.append(contentsOf: buffer.prefix(min(count, 4096 - message.count)))
                }
            }
        }

        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationReason == .exit, process.terminationStatus == 0, outputSize > 0 else {
            let details = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = "无法应用 xdelta 补丁。请核对补丁和原版游戏是否匹配。"
            throw StudioError(details.isEmpty ? prefix : "\(prefix)\n\(details.prefix(300))")
        }
    }

    private static func ioError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

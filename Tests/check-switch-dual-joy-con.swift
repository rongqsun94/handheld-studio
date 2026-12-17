import Darwin
import Foundation
@testable import ModernPlatforms

@main
struct SwitchDualJoyConCheck {
    static func main() {
        do {
            try verify()
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func verify() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 2 else { throw CheckFailure("Usage: check-switch-dual-joy-con EDEN_CLI EDEN_APP") }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let fixture = root.appending(path: ".build/switch-dual-joy-con-fixture/dual-joy-con.nro")
        let engine = URL(fileURLWithPath: arguments[0]).standardizedFileURL
        let application = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        let run = fixture.deletingLastPathComponent().appending(path: "Headless-\(UUID())", directoryHint: .isDirectory)
        let configuration = run.appending(path: "config/eden", directoryHint: .isDirectory)
        let data = run.appending(path: "data/eden", directoryHint: .isDirectory)
        let keys = data.appending(path: "keys", directoryHint: .isDirectory)
        let cache = run.appending(path: "cache", directoryHint: .isDirectory)
        for directory in [configuration, keys, cache] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Synthetic placeholders suppress the startup key dialog. The original NRO does not use keys.
        try ("header_key = " + String(repeating: "11", count: 32) + "\n").write(
            to: keys.appending(path: "prod.keys"), atomically: true, encoding: .utf8)
        try settings.write(to: configuration.appending(path: "qt-config.ini"), atomically: true, encoding: .utf8)

        let server = try SwitchMotionServer(supportPlay: true)
        defer { server.stop() }
        let environment = ProcessInfo.processInfo.environment.merging([
            "XDG_CONFIG_HOME": configuration.deletingLastPathComponent().path,
            "XDG_DATA_HOME": data.deletingLastPathComponent().path,
            "XDG_CACHE_HOME": cache.path,
            "SDL_VIDEODRIVER": "dummy",
            "SDL_AUDIODRIVER": "dummy",
        ]) { _, replacement in replacement }
        let motion = EdenMotionSettings.supportPlay(port: server.port)
        let session = try EdenUpdateSession.create(for: nil, game: fixture, application: application,
                                                   environment: environment, motion: motion)
        defer { try? FileManager.default.removeItem(at: session.directory) }

        let guestLog = data.appending(path: "log/eden_log.txt")
        let output = run.appending(path: "stdout.log")
        try Data().write(to: output)
        let capture = try FileHandle(forWritingTo: output)
        defer { try? capture.close() }
        let process = Process()
        process.executableURL = engine
        process.currentDirectoryURL = run
        process.arguments = ["--game", fixture.path, "--config", session.configuration.appending(path: "eden/qt-config.ini").path]
        process.environment = environment.merging(["XDG_CONFIG_HOME": session.configuration.path]) { _, replacement in replacement }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture
        process.standardError = capture
        try process.run()
        defer { stop(process) }
        print("Eden guest log: \(guestLog.path)")
        fflush(stdout)

        func wait(_ label: String, after: Int = -1, timeout: TimeInterval = 5,
                  where predicate: (Pair) -> Bool) throws -> Int {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                if let pair = pairs(in: guestLog).filter({ $0.frame > after }).first(where: predicate) {
                    guard pair.primary.buttons == 0, pair.support.buttons == 0 else {
                        throw CheckFailure("Motion changed buttons at guest frame \(pair.frame).")
                    }
                    print("\(label) at frame \(pair.frame): \(pair.primary), \(pair.support)")
                    fflush(stdout)
                    return pair.frame
                }
                Thread.sleep(forTimeInterval: 0.018)
            }
            throw CheckFailure("\(label) was not observed. See \(guestLog.path) and \(output.path).")
        }

        let ready = try wait("Two neutral Npads", timeout: 25) { $0.primary.neutral && $0.support.neutral }
        let startup = try String(contentsOf: guestLog, encoding: .utf8)
        guard startup.contains("HHS-JOY ready mask=00000018 style_result=00000000 hold_result=00000000") else {
            throw CheckFailure("The guest did not report holding two independent single Joy-Cons.")
        }

        server.aim(horizontal: 0.8, vertical: 0.66, pad: .primary)
        let first = try wait("Player 1 tilt, Player 2 neutral", after: ready) {
            $0.primary.acceleration[1] < -400 && $0.support.neutral
        }
        server.aim(horizontal: -0.8, vertical: -0.68, pad: .support)
        let opposite = try wait("Opposite simultaneous tilts", after: first) {
            $0.primary.acceleration[1] < -450 && $0.support.acceleration[1] > 450
        }
        server.reset(pad: .primary)
        let resetFirst = try wait("Player 1 reset, Player 2 still tilted", after: opposite) {
            $0.primary.neutral && $0.support.acceleration[1] > 450
        }
        server.reset(pad: .support)
        let center = try wait("Both independently recentered", after: resetFirst) {
            $0.primary.neutral && $0.support.neutral
        }
        server.swingTogether()
        let swing = try wait("Simultaneous forward swing", after: center) {
            $0.primary.gyro[0] < -350 && $0.support.gyro[0] < -350
        }
        _ = try wait("Both recovered from swing", after: swing) { $0.primary.neutral && $0.support.neutral }
        print("PASS independent guest motion samples, separate recentering and simultaneous gesture across two Joy-Cons.")
    }

    private static let settings = #"""
        [Renderer]
        backend\default=false
        backend=2
        [UI]
        check_for_updates\default=false
        check_for_updates=false
        first_start\default=false
        first_start=false
        [Miscellaneous]
        log_filter\default=false
        log_filter=*:Info Debug.Emulated:Info
        """#

    private static let reading = try! NSRegularExpression(pattern: #"HHS-JOY frame=(\d+) player=(\d+) id=(\d+) style=(\w+) pad=1 device=(\d+) sensor=1 sample=(\d+) buttons=([0-9a-f]+) left=0,0 right=0,0 accel=(-?\d+,-?\d+,-?\d+) gyro=(-?\d+,-?\d+,-?\d+)"#)

    private static func pairs(in file: URL) -> [Pair] {
        guard let log = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var primary: [Int: Sample] = [:]
        var support: [Int: Sample] = [:]
        for match in reading.matches(in: log, range: NSRange(log.startIndex..., in: log)) {
            let fields = (1..<match.numberOfRanges).compactMap { index in
                Range(match.range(at: index), in: log).map { String(log[$0]) }
            }
            guard fields.count == 9, let frame = Int(fields[0]), let number = Int(fields[1]),
                  let id = Int(fields[2]), let device = Int(fields[4]), let sequence = Int(fields[5]), sequence > 0,
                  let buttons = UInt64(fields[6], radix: 16) else { continue }
            let acceleration = fields[7].split(separator: ",").compactMap { Int($0) }
            let gyro = fields[8].split(separator: ",").compactMap { Int($0) }
            guard acceleration.count == 3, gyro.count == 3 else { continue }
            let sample = Sample(sequence: sequence, buttons: buttons, acceleration: acceleration, gyro: gyro)
            if number == 1, id == 0, fields[3] == "JoyLeft", device == 0 { primary[frame] = sample }
            if number == 2, id == 1, fields[3] == "JoyRight", device == 1 { support[frame] = sample }
        }
        return primary.keys.sorted().compactMap { frame in
            guard let first = primary[frame], let second = support[frame] else { return nil }
            return Pair(frame: frame, primary: first, support: second)
        }
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    private struct Sample: CustomStringConvertible {
        let sequence: Int
        let buttons: UInt64
        let acceleration: [Int]
        let gyro: [Int]

        var neutral: Bool {
            abs(acceleration[0]) < 100 && abs(acceleration[1]) < 100 && acceleration[2] < -850 &&
            gyro.allSatisfy { abs($0) < 90 }
        }

        var description: String { "sample=\(sequence) accel=\(acceleration) gyro=\(gyro) buttons=\(buttons)" }
    }

    private struct Pair {
        let frame: Int
        let primary: Sample
        let support: Sample
    }

    private struct CheckFailure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }
}

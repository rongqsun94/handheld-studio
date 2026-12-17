import Darwin
import Foundation
@testable import ModernPlatforms

@main
struct SwitchMotionCheck {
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
        guard arguments.count <= 2 else { throw Failure("Usage: check-switch-motion [eden.app] [left|right|handheld]") }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let bundle = arguments.first.map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? root.appending(path: "dist/Engines/eden.app", directoryHint: .isDirectory)
        let headlessEngine = ProcessInfo.processInfo.environment["HHS_MOTION_EDEN_CLI"].map { URL(fileURLWithPath: $0) }
        let engine = headlessEngine ?? bundle.appending(path: "Contents/MacOS/eden")
        let name = arguments.count == 2 ? arguments[1] : "right"
        guard let controller = Controller(rawValue: name) else { throw Failure("Choose left, right or handheld.") }
        let style = controller.style
        let fixture = ProcessInfo.processInfo.environment["HHS_MOTION_FIXTURE"].map { URL(fileURLWithPath: $0) }
            ?? root.appending(path: ".build/switch-motion-fixture/motion.nro")
        guard FileManager.default.isExecutableFile(atPath: engine.path),
              FileManager.default.isReadableFile(atPath: fixture.path) else {
            throw Failure("The Eden executable and the fixture built by Tests/build-switch-motion-fixture.py are required.")
        }

        let run = fixture.deletingLastPathComponent().appending(path: "eden-\(name)-\(UUID())", directoryHint: .isDirectory)
        let settings = run.appending(path: "config/eden", directoryHint: .isDirectory)
        let data = run.appending(path: "data/eden", directoryHint: .isDirectory)
        let cache = run.appending(path: "cache", directoryHint: .isDirectory)
        let keys = data.appending(path: "keys", directoryHint: .isDirectory)
        for directory in [settings, keys, cache] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Generated placeholders allow the retail-key prompt to be skipped in this isolated NRO run.
        // The guest does not use keys or firmware.
        try syntheticKeys.write(to: keys.appending(path: "prod.keys"), atomically: true, encoding: .utf8)
        let server = try SwitchMotionServer()
        defer { server.stop() }
        let renderSettings = headlessEngine != nil ? "[Renderer]\nbackend\\default=false\nbackend=2\n" : ""
        try (renderSettings + baseConfiguration).write(to: settings.appending(path: "qt-config.ini"),
                                                       atomically: true, encoding: .utf8)
        let environment = ProcessInfo.processInfo.environment.merging([
            "XDG_CONFIG_HOME": settings.deletingLastPathComponent().path,
            "XDG_DATA_HOME": data.deletingLastPathComponent().path,
            "XDG_CACHE_HOME": cache.path,
        ]) { _, replacement in replacement }
        let motion = EdenMotionSettings(port: server.port, controller: controller.motionController)
        let session = try EdenUpdateSession.create(for: nil, game: fixture, application: bundle, environment: environment,
                                                   motion: motion)
        defer { try? FileManager.default.removeItem(at: session.directory) }

        let log = data.appending(path: "log/eden_log.txt")
        let output = run.appending(path: "stdout.log")
        try Data().write(to: output)
        let capture = try FileHandle(forWritingTo: output)
        defer { try? capture.close() }
        print("Eden log: \(log.path)")
        fflush(stdout)
        let process = Process()
        process.executableURL = engine
        process.currentDirectoryURL = run
        var launchEnvironment = environment
        launchEnvironment["XDG_CONFIG_HOME"] = session.configuration.path
        if headlessEngine != nil {
            process.arguments = ["--game", fixture.path, "--config",
                                 session.configuration.appending(path: "eden/qt-config.ini").path]
            launchEnvironment["SDL_VIDEODRIVER"] = "dummy"
            launchEnvironment["SDL_AUDIODRIVER"] = "dummy"
        } else {
            process.arguments = try ModernLauncher.launchArguments(for: fixture, engine: .eden).filter { $0 != "-f" }
        }
        process.environment = launchEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture
        process.standardError = capture
        try process.run()
        defer { stop(process) }

        let expression = try NSRegularExpression(pattern:
            #"HHS-MOTION style=(\w+) side=(\d+) connected=1 sample=(\d+) accel=(-?\d+),(-?\d+),(-?\d+) gyro=(-?\d+),(-?\d+),(-?\d+) left=(-?\d+),(-?\d+) right=(-?\d+),(-?\d+) buttons=([0-9a-f]+)"#)
        func readLog() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        func samples() -> [Sample] {
            let content = readLog()
            return expression.matches(in: content, range: NSRange(content.startIndex..., in: content)).compactMap { match in
                let fields = (1..<match.numberOfRanges).compactMap { index in
                    Range(match.range(at: index), in: content).map { String(content[$0]) }
                }
                guard fields.count == 14, fields[0] == style, Int(fields[1]) == controller.side else { return nil }
                return Sample(fields: fields)
            }
        }

        func wait(_ label: String, after: Int = 0, timeout: TimeInterval = 5,
                  predicate: (Sample) -> Bool) throws -> Sample {
            let end = ProcessInfo.processInfo.systemUptime + timeout
            while process.isRunning, ProcessInfo.processInfo.systemUptime < end {
                if let match = samples().first(where: { $0.sequence > after && predicate($0) }) {
                    guard match.neutralButtonsAndSticks else { throw Failure("\(label) unexpectedly changed a button or stick.") }
                    print("\(label) \(style) side=\(controller.side) \(match)")
                    return match
                }
                Thread.sleep(forTimeInterval: 0.020)
            }
            guard process.isRunning else { throw Failure("Eden exited with \(process.terminationStatus). See \(output.path).") }
            throw Failure("Missing \(label). See \(log.path).")
        }

        let neutral = try wait("Neutral", timeout: 25) { sample in
            server.isConnected && sample.isNeutral
        }
        let connectedLog = readLog()
        guard connectedLog.contains("HHS-MOTION style mask=0000001a result=00000000"),
              connectedLog.contains("HHS-MOTION pad style=\(style) id=\(controller.padID) buttons=0") else {
            throw Failure("The guest did not confirm its restricted HID mask and controller ID. See \(log.path).")
        }
        if ProcessInfo.processInfo.environment["HHS_MOTION_EXPECT_APPLET"] == "1" {
            guard connectedLog.contains("HHS-MOTION applet result=00000000 players=1 id=\(controller.padID)") else {
                throw Failure("The controller applet did not confirm the expected pad. See \(log.path).")
            }
            print("Controller applet returned one player at controller ID 0x\(controller.padID).")
        }
        print("Guest requested HID styles 0x1a and connected \(style) at controller ID 0x\(controller.padID).")
        server.aim(horizontal: 0.75, vertical: 0)
        let right = try wait("Aim right", after: neutral.sequence) { $0.gyro[2] > 150 }
        server.aim(horizontal: -0.75, vertical: 0)
        let left = try wait("Aim left", after: right.sequence) { $0.gyro[2] < -150 }
        server.aim(horizontal: 0, vertical: 0.65)
        let tilt = try wait("Tilt", after: left.sequence) { $0.accel[1] < -350 }
        server.reset()
        let ready = try wait("Recenter", after: tilt.sequence) { $0.isNeutral }
        server.swing()
        let swing = try wait("Swing", after: ready.sequence) {
            $0.gyro[0] < -350 && abs($0.accel[1]) > 350
        }
        let recovery = try wait("Recovery", after: swing.sequence) { $0.isNeutral }
        guard samples().filter({ (neutral.sequence...recovery.sequence).contains($0.sequence) })
            .allSatisfy(\.neutralButtonsAndSticks) else { throw Failure("Motion changed regular controller inputs.") }
        print("PASS restricted HID guest received aiming, tilt, swing and recovery without changing buttons or sticks.")
    }

    private static let baseConfiguration = #"""
        [UI]
        check_for_updates\default=false
        check_for_updates=false
        first_start\default=false
        first_start=false
        [Miscellaneous]
        log_filter\default=false
        log_filter=*:Info Debug.Emulated:Info
        """#

    private static var syntheticKeys: String {
        let header = "header_key = " + String(repeating: "11", count: 32) + "\n"
        let names = ["master_key", "key_area_key_application", "key_area_key_ocean", "key_area_key_system", "titlekek"]
        return header + (0..<32).flatMap { index in
            names.map { "\($0)_\(String(format: "%02x", index)) = \(String(repeating: "22", count: 16))\n" }
        }.joined()
    }

    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let end = ProcessInfo.processInfo.systemUptime + 2
        while process.isRunning, ProcessInfo.processInfo.systemUptime < end { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }

    private enum Controller: String {
        case left, right, handheld

        var motionController: EdenMotionSettings.Controller {
            switch self {
            case .left: .joyConLeft
            case .right: .joyConRight
            case .handheld: .handheld
            }
        }

        var style: String {
            switch self {
            case .left: "JoyLeft"
            case .right: "JoyRight"
            case .handheld: "Handheld"
            }
        }

        var side: Int {
            switch self {
            case .left: 0
            case .right: 1
            case .handheld: 2
            }
        }

        var padID: String { self == .handheld ? "20" : "0" }
    }
}

private struct Sample: CustomStringConvertible {
    let sequence: Int
    let accel: [Int]
    let gyro: [Int]
    let neutralButtonsAndSticks: Bool

    init?(fields: [String]) {
        guard let sequence = Int(fields[2]), let buttons = Int(fields[13], radix: 16) else { return nil }
        let channels = fields[3..<13].compactMap { Int($0) }
        guard channels.count == 10 else { return nil }
        self.sequence = sequence
        accel = Array(channels[0..<3])
        gyro = Array(channels[3..<6])
        neutralButtonsAndSticks = buttons == 0 && channels[6..<10].allSatisfy { $0 == 0 }
    }

    var isNeutral: Bool {
        abs(accel[0]) < 100 && abs(accel[1]) < 100 && accel[2] < -850 && gyro.allSatisfy { abs($0) < 70 }
    }

    var description: String { "sample=\(sequence) accel=\(accel) gyro=\(gyro)" }
}

private struct Failure: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }
}

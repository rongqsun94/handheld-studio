import CryptoKit
import Darwin
import Dispatch
import Foundation
import RetroBridge
import ROMCatalog
import StudioCoreSupport

enum PerformanceAudit {
    private enum Scenario: String {
        case idle, buttons, quina, minesweeper

        var identifier: String { "\(rawValue)-v1" }

        func apply(to session: OpaquePointer, step: Int) {
            var buttons: UInt16 = 0
            var touch: (x: Int, y: Int)?
            switch self {
            case .idle:
                return
            case .buttons:
                switch step % 180 {
                case 30...33: buttons = 1 << 3
                case 60...63: buttons = 1 << 8
                case 90...93: buttons = 1 << 6
                case 105...108: buttons = 1 << 7
                case 120...123: buttons = 1 << 4
                case 135...138: buttons = 1 << 5
                default: break
                }
            case .quina:
                switch step {
                case 180...183: buttons = 1 << 3
                case 235...238: touch = (110, 50)
                case 330... where step % 35 < 4:
                    let keys = [(18, 99), (40, 99), (60, 99), (95, 99), (235, 158)]
                    touch = keys[(step / 35) % keys.count]
                default: break
                }
            case .minesweeper:
                if step >= 180, step % 18 < 3 {
                    let entries = [4, 7, 5, 6, 8]
                    let button = entries[(step / 18 * 13 + step / 95) % entries.count]
                    buttons = 1 << button
                }
            }

            if let touch {
                let x = Int16((2 * Double(touch.x) / 256 - 1) * 32_764)
                let y = Int16(50 + Double(touch.y) / 192 * 32_714)
                rb_set_input(session, buttons, x, y, true)
            } else {
                rb_set_input(session, buttons, 0, 0, false)
            }
        }
    }

    private struct Options {
        var core: URL?
        var rom: URL?
        var vulkan: URL?
        var scale: UInt32?
        var warmUp = 120
        var frames = 600
        var interpreter = false
        var scenario = Scenario.idle

        init(_ arguments: ArraySlice<String>) throws {
            var remaining = arguments
            while let argument = remaining.popFirst() {
                switch argument {
                case "--core", "--vulkan":
                    guard let path = remaining.popFirst() else { throw AuditError("Expected a path after \(argument).") }
                    let url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL
                    if argument == "--core" { core = url } else { vulkan = url }
                case "--frames", "--warm-up", "--scale":
                    let range = argument == "--frames" ? 1...100_000 : argument == "--warm-up" ? 0...8_192 : 1...3
                    guard let value = remaining.popFirst().flatMap(Int.init), range.contains(value) else {
                        throw AuditError("Expected an integer from \(range.lowerBound) to \(range.upperBound) after \(argument).")
                    }
                    if argument == "--frames" { frames = value }
                    else if argument == "--warm-up" { warmUp = value }
                    else { scale = UInt32(value) }
                case "--interpreter":
                    interpreter = true
                case "--scenario":
                    guard let value = remaining.popFirst().flatMap(Scenario.init(rawValue:)) else {
                        throw AuditError("Expected idle, buttons, quina, or minesweeper after --scenario.")
                    }
                    scenario = value
                default:
                    guard !argument.hasPrefix("-"), rom == nil else {
                        throw AuditError("Unexpected performance argument: \(argument).")
                    }
                    rom = URL(fileURLWithPath: NSString(string: argument).expandingTildeInPath).standardizedFileURL
                }
            }
        }
    }

    struct Result: Encodable {
        let rom: String
        let romSHA256: String
        let core: String
        let coreSHA256: String
        let coreVersion: String?
        let renderer: String
        let vulkanSHA256: String?
        let host: String
        let input: String
        let warmUpFrames: Int
        let measuredFrames: Int
        let outputWidth: UInt32
        let outputHeight: UInt32
        let nonBlackFrameSamples: Int
        let sampledVisualChanges: Int
        let elapsedMilliseconds: Double
        let measurement: EmulationPerformance.Report
    }

    static func run(_ arguments: ArraySlice<String>) throws -> Result {
        let options = try Options(arguments)
        guard let core = options.core, let rom = options.rom,
              let platform = ROMPlatform.fromExtension(rom.pathExtension), platform.coreName != nil else {
            throw AuditError("Supply --core FILE and one GB, GBC, GBA, DS or 3DS game.")
        }
        guard (!options.interpreter || platform == .nds),
              (options.vulkan != nil || options.scale == nil),
              (options.vulkan == nil || platform == .threeDS) else {
            throw AuditError("Use --interpreter for DS, or --vulkan FILE [--scale N] for 3DS.")
        }
        guard options.scenario != .quina || platform == .nds,
              options.scenario != .minesweeper || platform == .threeDS else {
            throw AuditError("The quina and minesweeper scenarios require DS and 3DS respectively.")
        }
        let files = FileManager.default
        let coreHash = try digest(core)
        let romHash = try digest(rom)
        let vulkanHash = try options.vulkan.map(digest)
        let sandbox = files.temporaryDirectory.appending(path: "HandheldPerformance-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: sandbox, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: sandbox) }
        let previousDirectory = files.currentDirectoryPath
        guard files.changeCurrentDirectoryPath(sandbox.path) else {
            throw AuditError("Unable to enter the temporary performance profile.")
        }
        defer { _ = files.changeCurrentDirectoryPath(previousDirectory) }
        let system = sandbox.appending(path: "system", directoryHint: .isDirectory)
        let saves = sandbox.appending(path: "saves", directoryHint: .isDirectory)
        try files.createDirectory(at: system, withIntermediateDirectories: false)
        try files.createDirectory(at: saves, withIntermediateDirectories: false)
        let program = ThreeDSFile.requiresInstallation(rom) ? try Audit.prepareApplication(rom, in: saves) : rom

        // Native cores may print to stdout. Route their logs away from the JSON stream.
        let output = dup(STDOUT_FILENO)
        guard output >= 0 else { throw AuditError("Unable to preserve the report output stream.") }
        defer { close(output) }
        fflush(nil)
        guard dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else { throw AuditError("Unable to redirect core logs.") }
        defer {
            fflush(nil)
            _ = dup2(output, STDOUT_FILENO)
        }

        var error = [CChar](repeating: 0, count: 1_024)
        let session: OpaquePointer?
        let renderer: String
        if let vulkan = options.vulkan {
            let scale = options.scale ?? 2
            session = rb_create_3ds_high_resolution(core.path, program.path, system.path, saves.path,
                                                   vulkan.path, scale, &error, error.count)
            renderer = "vulkan-\(scale)x"
        } else if platform == .nds && options.interpreter {
            session = rb_create_ds(core.path, program.path, nil, nil, system.path, saves.path, true, &error, error.count)
            renderer = "software-ds-interpreter"
        } else {
            session = rb_create(core.path, program.path, system.path, saves.path, &error, error.count)
            renderer = platform == .threeDS ? "software-3ds" : "core-default"
        }
        guard let session else { throw AuditError(String(cString: error)) }
        defer { rb_destroy(session) }

        let performance = EmulationPerformance()
        var lastSequence: UInt64 = 0
        var previousVisualHash: UInt64?
        var sampledVisualChanges = 0
        var nonBlackFrameSamples = 0
        var start = DispatchTime.now().uptimeNanoseconds
        for index in 0..<(options.warmUp + options.frames) {
            if index == options.warmUp { start = DispatchTime.now().uptimeNanoseconds }
            let collecting = index >= options.warmUp
            options.scenario.apply(to: session, step: index)
            let ran = collecting ? performance.measure(.coreFrame) { rb_run(session) } : rb_run(session)
            guard ran else {
                throw AuditError(rb_error(session).map { String(cString: $0) } ?? "Core stopped running.")
            }
            if collecting { performance.noteCoreAudio(frames: rb_audio(session).frames) }
            let frame = rb_frame(session)
            if frame.sequence != lastSequence {
                lastSequence = frame.sequence
                let image = collecting
                    ? performance.measure(.presentationCopy) { makeImage(frame, platform: platform) }
                    : makeImage(frame, platform: platform)
                if image && collecting {
                    performance.notePresentationCopy(bytes: Int(frame.height) * frame.stride)
                    if let sample = visualSample(of: frame) {
                        if let previousVisualHash, sample.hash != previousVisualHash { sampledVisualChanges += 1 }
                        previousVisualHash = sample.hash
                        if sample.nonBlack { nonBlackFrameSamples += 1 }
                    }
                }
            }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let frame = rb_frame(session)
        let fps = rb_fps(session)
        let measurement = performance.report(source: "headless-unpaced", targetFPS: fps.isFinite && fps > 0 ? fps : nil)
        guard nonBlackFrameSamples > 0 else { throw AuditError("No non-black image sample was rendered during the measured frames.") }
        return Result(rom: rom.lastPathComponent, romSHA256: romHash, core: core.lastPathComponent, coreSHA256: coreHash,
                      coreVersion: rb_library_version(session).map { String(cString: $0) }, renderer: renderer,
                      vulkanSHA256: vulkanHash, host: "\(ROMPlatform.coreArchitecture) \(ProcessInfo.processInfo.operatingSystemVersionString)",
                      input: options.scenario.identifier, warmUpFrames: options.warmUp,
                      measuredFrames: options.frames, outputWidth: frame.width, outputHeight: frame.height,
                      nonBlackFrameSamples: nonBlackFrameSamples, sampledVisualChanges: sampledVisualChanges,
                      elapsedMilliseconds: elapsed, measurement: measurement)
    }

    private static func makeImage(_ frame: RBFrame, platform: ROMPlatform) -> Bool {
        guard let image = RetroMedia.image(from: frame) else { return false }
        if platform == .nds { _ = RetroMedia.stackedDSScreens(image) }
        if platform == .threeDS { _ = RetroMedia.stackedThreeDSScreens(image) }
        return true
    }

    private static func visualSample(of frame: RBFrame) -> (hash: UInt64, nonBlack: Bool)? {
        guard let pixels = frame.pixels else { return nil }
        var hash: UInt64 = 14_695_981_039_346_656_037
        var nonBlack = false
        for row in 0..<12 {
            for column in 0..<12 {
                let offset = row * Int(frame.height) / 12 * frame.stride + column * Int(frame.width) / 12 * 4
                for channel in 0..<3 {
                    let value = pixels[offset + channel]
                    hash = (hash ^ UInt64(value)) &* 1_099_511_628_211
                    if value > 4 { nonBlack = true }
                }
            }
        }
        return (hash, nonBlack)
    }

    private static func digest(_ file: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let bytes = try input.read(upToCount: 1 << 20), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

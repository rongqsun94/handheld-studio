import Dispatch
import Foundation

public final class EmulationPerformance: @unchecked Sendable {
    public enum Stage: String, CaseIterable, Sendable {
        case coreFrame, presentationCopy, softwareTextureUpload, frameInterval, frameDelivery, mainRunLoopInterval, saveIO, snapshot
    }

    public struct Timing: Encodable, Sendable {
        public let count: UInt64
        public let sampledCount: Int
        public let p50Milliseconds: Double
        public let p95Milliseconds: Double
        public let p99Milliseconds: Double
        public let maxMilliseconds: Double
    }

    public struct Report: Encodable, Sendable {
        public let schemaVersion = 1
        public let source: String
        public let targetFPS: Double?
        public let timings: [String: Timing]
        public let stagesWithoutSamples: [String]
        public let presentationCopies: UInt64
        public let presentationBytes: UInt64
        public let sharedMetalPresentations: UInt64
        public let softwareTextureUploadBytes: UInt64
        public let softwareMetalPresentations: UInt64
        public let coreAudioFrames: UInt64
        public let audioOutput: AudioPerformanceCounters?
    }

    private struct TimingWindow {
        var values: [UInt64] = []
        var next = 0
        var count: UInt64 = 0
        var maximum: UInt64 = 0

        mutating func append(_ value: UInt64) {
            count += 1
            maximum = max(maximum, value)
            if values.count < EmulationPerformance.windowSize {
                values.append(value)
            } else {
                values[next] = value
                next = (next + 1) % EmulationPerformance.windowSize
            }
        }

        func statistics() -> Timing {
            let sorted = values.sorted()
            func percentile(_ fraction: Double) -> Double {
                let index = Int(ceil(Double(sorted.count) * fraction)) - 1
                return Double(sorted[index]) / 1_000_000
            }
            return Timing(count: count, sampledCount: sorted.count,
                          p50Milliseconds: percentile(0.50), p95Milliseconds: percentile(0.95),
                          p99Milliseconds: percentile(0.99), maxMilliseconds: Double(maximum) / 1_000_000)
        }
    }

    private static let windowSize = 8_192
    private static let environmentKey = "HANDHELD_PERF_REPORT"
    private let output: URL?
    private let lock = NSLock()
    private var windows: [Stage: TimingWindow] = [:]
    private var presentationCopies: UInt64 = 0
    private var presentationBytes: UInt64 = 0
    private var sharedMetalPresentations: UInt64 = 0
    private var softwareTextureUploadBytes: UInt64 = 0
    private var softwareMetalPresentations: UInt64 = 0
    private var coreAudioFrames: UInt64 = 0

    public init(output: URL? = nil) {
        self.output = output
    }

    public static var isConfigured: Bool {
        ProcessInfo.processInfo.environment[environmentKey]?.isEmpty == false
    }

    public static func configured() -> EmulationPerformance? {
        guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else { return nil }
        let url = path == "1"
            ? FileManager.default.temporaryDirectory.appending(path: "HandheldPerformance.json")
            : URL(fileURLWithPath: path)
        return EmulationPerformance(output: url)
    }

    public func measure<Value>(_ stage: Stage, _ action: () throws -> Value) rethrows -> Value {
        let start = DispatchTime.now().uptimeNanoseconds
        defer { record(stage, since: start) }
        return try action()
    }

    public func record(_ stage: Stage, since start: UInt64) {
        record(stage, nanoseconds: DispatchTime.now().uptimeNanoseconds - start)
    }

    public func record(_ stage: Stage, nanoseconds: UInt64) {
        lock.withLock { windows[stage, default: TimingWindow()].append(nanoseconds) }
    }

    public func notePresentationCopy(bytes: Int) {
        guard bytes > 0 else { return }
        lock.withLock {
            presentationCopies += 1
            presentationBytes += UInt64(bytes)
        }
    }

    public func noteCoreAudio(frames: Int) {
        guard frames > 0 else { return }
        lock.withLock { coreAudioFrames += UInt64(frames) }
    }

    public func noteSharedMetalPresentation() {
        lock.withLock { sharedMetalPresentations += 1 }
    }

    public func noteSoftwareTextureUpload(bytes: Int, since start: UInt64) {
        guard bytes > 0 else { return }
        let duration = DispatchTime.now().uptimeNanoseconds - start
        lock.withLock {
            windows[.softwareTextureUpload, default: TimingWindow()].append(duration)
            softwareTextureUploadBytes += UInt64(bytes)
        }
    }

    public func noteSoftwareMetalPresentation() {
        lock.withLock { softwareMetalPresentations += 1 }
    }

    public func report(source: String, targetFPS: Double?, audio: AudioPerformanceCounters? = nil) -> Report {
        let (windows, copies, bytes, metal, uploaded, softwareMetal, frames) = lock.withLock {
            (windows, presentationCopies, presentationBytes, sharedMetalPresentations,
             softwareTextureUploadBytes, softwareMetalPresentations, coreAudioFrames)
        }
        let timings = Dictionary(uniqueKeysWithValues: windows.map { ($0.key.rawValue, $0.value.statistics()) })
        return Report(source: source, targetFPS: targetFPS, timings: timings,
                      stagesWithoutSamples: Stage.allCases.filter { windows[$0] == nil }.map(\.rawValue),
                      presentationCopies: copies, presentationBytes: bytes, sharedMetalPresentations: metal,
                      softwareTextureUploadBytes: uploaded, softwareMetalPresentations: softwareMetal,
                      coreAudioFrames: frames, audioOutput: audio)
    }

    public func writeReport(source: String, targetFPS: Double?, audio: AudioPerformanceCounters?) throws {
        guard let output else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report(source: source, targetFPS: targetFPS, audio: audio))
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: output, options: .atomic)
    }
}

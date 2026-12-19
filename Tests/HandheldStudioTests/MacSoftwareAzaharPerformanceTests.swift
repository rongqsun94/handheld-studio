import AppKit
import CryptoKit
import ImageIO
import ROMCatalog
import StudioCoreSupport
import SwiftUI
import Testing
@testable import HandheldStudio

@Suite(.serialized)
struct MacSoftwareAzaharPerformanceTests {
    private enum Mode: String, Encodable, CaseIterable {
        case metal, raster

        var presentation: ThreeDSPresentationPreference { self == .metal ? .automatic : .raster }
    }

    private struct Activity: Encodable {
        let presentationCopies: UInt64
        let presentationBytes: UInt64
        let softwareMetalPresentations: UInt64
        let softwareTextureUploadBytes: UInt64

        init(from before: EmulationPerformance.Report, to after: EmulationPerformance.Report) {
            presentationCopies = after.presentationCopies - before.presentationCopies
            presentationBytes = after.presentationBytes - before.presentationBytes
            softwareMetalPresentations = after.softwareMetalPresentations - before.softwareMetalPresentations
            softwareTextureUploadBytes = after.softwareTextureUploadBytes - before.softwareTextureUploadBytes
        }
    }

    private struct Sample: Encodable {
        let count: UInt64
        let elapsedMilliseconds: Double
        let operationsPerSecond: Double
        let activity: Activity

        init(count: UInt64, elapsedMilliseconds: Double, activity: Activity) {
            self.count = count
            self.elapsedMilliseconds = elapsedMilliseconds
            operationsPerSecond = Double(count) * 1_000 / elapsedMilliseconds
            self.activity = activity
        }
    }

    private struct Measurement: Encodable {
        let mode: Mode
        let renderer = "software-3ds"
        let fixtureSHA256: String
        let coreSHA256: String
        let width = 400
        let height = 480
        let playback: Sample
        let screenshots: Sample
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANDHELD_MEASURE_SOFTWARE_AZAHAR"] == "1"))
    @MainActor
    func nativeSoftware3DSMetalAndRasterMeasurement() async throws {
        try #require(EmulationPerformance.isConfigured, "Set HANDHELD_PERF_REPORT to collect frame counters.")
        try #require(SoftwareMetalDisplay.isAvailable, "A supported Metal device is required.")
        let application = NSApplication.shared
        let wasProhibited = application.activationPolicy() == .prohibited
        if wasProhibited { try #require(application.setActivationPolicy(.accessory)) }
        defer { if wasProhibited { application.setActivationPolicy(.prohibited) } }

        let temporary = FileManager.default.temporaryDirectory.appending(path: "hhs-azahar-measure-\(UUID())")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/fixtures/2048-3ds.3dsx")
        let fixtureSHA256 = try digest(fixture)

        for mode in Mode.allCases {
            let paths = StudioPaths(data: temporary.appending(path: mode.rawValue))
            let library = Library(paths: paths)
            let game = try #require(try library.insert([fixture]))
            try library.setThreeDSResolution(.native, for: game)
            try library.setThreeDSTexturePackEnabled(false, for: game)
            let core = try #require(paths.enhancedCore(for: .threeDS))
            try #require(core.lastPathComponent == ROMPlatform.azaharUnifiedCore)
            let measurement = try await measure(try #require(library.selection), mode: mode, paths: paths,
                                                fixtureSHA256: fixtureSHA256, coreSHA256: digest(core))
            let data = try JSONEncoder().encode(measurement)
            print("HHS_SOFTWARE_AZAHAR_MEASUREMENT \(String(decoding: data, as: UTF8.self))")
        }
    }

    @MainActor
    private func measure(_ game: Game, mode: Mode, paths: StudioPaths,
                         fixtureSHA256: String, coreSHA256: String) async throws -> Measurement {
        let runtime = Runtime(paths: paths, threeDSPresentation: mode.presentation)
        runtime.muted = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 660),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PlayerView(runtime: runtime, game: game, onClose: {}))
        window.center()
        window.orderFrontRegardless()
        defer {
            runtime.terminate()
            window.close()
        }

        try await runtime.openInBackground(game)
        try #require(runtime.threeDSResolution == .native && !runtime.threeDSTexturePackActive && !runtime.directMetalEnabled)
        let session = try #require(runtime.snapshotSessionIdentity)
        let performance = try #require(runtime.video.performance)
        try await waitForMacCoreTestCondition("Azahar did not produce 30 warm-up frames", timeout: .seconds(15)) {
            runtime.completedCoreFrames >= 30 && runtime.video.frame != nil
        }
        do {
            let frame = try #require(runtime.video.frame)
            try #require(frame.width == 400 && frame.height == 480)
            try #require(runtime.softwareMetalEnabled == (mode == .metal))
            try #require((frame.softwareRaster != nil) == (mode == .metal))
        }

        let startFrame = runtime.completedCoreFrames
        let beforePlayback = report(performance)
        let playbackStart = DispatchTime.now()
        try await waitForMacCoreTestCondition("Azahar did not produce 60 measured frames", timeout: .seconds(15)) {
            runtime.completedCoreFrames >= startFrame + 60
        }
        let playbackMilliseconds = milliseconds(since: playbackStart)
        let measuredFrames = runtime.completedCoreFrames - startFrame
        let playback = Activity(from: beforePlayback, to: report(performance))
        if mode == .metal {
            try #require(playback.presentationCopies == 0 && playback.presentationBytes == 0)
            try #require(playback.softwareMetalPresentations > 0 && playback.softwareTextureUploadBytes > 0)
        } else {
            try #require(playback.presentationCopies > 0 && playback.presentationBytes > 0)
            try #require(playback.softwareMetalPresentations == 0 && playback.softwareTextureUploadBytes == 0)
        }

        runtime.togglePause()
        try await waitForMacCoreTestCondition("Azahar still had a continuous frame in flight after pausing") {
            runtime.paused && !runtime.hasContinuousFrameInFlight
        }
        let pausedSequence = try #require(runtime.videoSequence)
        let pausedCoreFrames = runtime.completedCoreFrames
        let pngs = (0..<5).map { paths.data.appending(path: "capture-\($0).png") }
        let beforeScreenshots = report(performance)
        let screenshotStart = DispatchTime.now()
        for png in pngs {
            try await runtime.screenshot(to: png, sessionID: session)
        }
        let screenshotMilliseconds = milliseconds(since: screenshotStart)
        let screenshots = Activity(from: beforeScreenshots, to: report(performance))
        try #require(runtime.videoSequence == pausedSequence && runtime.completedCoreFrames == pausedCoreFrames)
        try #require(screenshots.presentationCopies == (mode == .metal ? UInt64(pngs.count) : 0))
        for png in pngs {
            let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            try #require(image.width == 400 && image.height == 480)
        }
        try await runtime.closeInBackground()
        return Measurement(mode: mode, fixtureSHA256: fixtureSHA256, coreSHA256: coreSHA256,
                           playback: Sample(count: measuredFrames, elapsedMilliseconds: playbackMilliseconds, activity: playback),
                           screenshots: Sample(count: UInt64(pngs.count), elapsedMilliseconds: screenshotMilliseconds,
                                               activity: screenshots))
    }

    private func report(_ performance: EmulationPerformance) -> EmulationPerformance.Report {
        performance.report(source: "mounted-software-azahar", targetFPS: 60)
    }

    private func milliseconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    private func digest(_ file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
    }
}

import CoreGraphics
import Foundation
import ROMCatalog
import Testing
@testable import HandheldStudio

private let rtcFixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/fixtures/ds-host-clock.nds")

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: rtcFixture.path) &&
                   [(try? StudioPaths().core(ROMPlatform.dsUnifiedCore)),
                    (try? StudioPaths().core(ROMPlatform.dsClockCore))].contains { $0 != nil }))
    @MainActor
    func dsHostClockTracksLiveTimeAndIsolatesInputReplay() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ds-clock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rtcFixture]))
        #expect(game.dsClock == .mac)

        let runtime = Runtime(paths: paths)
        defer { runtime.terminate() }
        runtime.muted = true
        try await runtime.openInBackground(game)
        runtime.togglePause()
        advanceClockFrames(18, runtime)
        let initial = try clockReading(runtime)
        try await runtime.saveSnapshot(1)
        try await Task.sleep(for: .milliseconds(2200))
        advanceClockFrames(4, runtime)
        let resumed = try clockReading(runtime)
        #expect(clockAdvance(from: initial, to: resumed) >= 2)

        try await runtime.loadSnapshot(1)
        advanceClockFrames(4, runtime)
        let restored = try clockReading(runtime)
        #expect(clockAdvance(from: resumed, to: restored) <= 1)

        let replay = folder.appending(path: "clock.hhreplay")
        try await runtime.startInputRecordingInBackground(to: replay)
        advanceClockFrames(4, runtime)
        let recordStart = try clockReading(runtime)
        try await Task.sleep(for: .milliseconds(2200))
        advanceClockFrames(4, runtime)
        let recordEnd = try clockReading(runtime)
        #expect(clockAdvance(from: recordStart, to: recordEnd) <= 1)
        try await runtime.stopInputRecordingInBackground()
        advanceClockFrames(4, runtime)
        let normal = try clockReading(runtime)
        #expect(clockAdvance(from: recordStart, to: normal) >= 2)

        try await runtime.playInputReplayInBackground(from: replay)
        advanceClockFrames(8, runtime)
        #expect(runtime.inputReplayMode == .finished)
        #expect(runtime.status?.contains("最后一帧一致") == true)
        #expect(try clockReading(runtime) == recordEnd)
        try await runtime.stopInputReplayInBackground()
        try await Task.sleep(for: .milliseconds(2200))
        advanceClockFrames(4, runtime)
        #expect(try clockAdvance(from: normal, to: clockReading(runtime)) >= 2)
        try await runtime.closeInBackground()

        try library.setDSClock(.emulated, for: game)
        let emulated = try #require(Library(paths: paths).selection)
        #expect(emulated.dsClock == .emulated)
        try await runtime.openInBackground(emulated)
        runtime.togglePause()
        try await runtime.loadSnapshot(1)
        advanceClockFrames(4, runtime)
        #expect(try clockAdvance(from: initial, to: clockReading(runtime)) <= 1)
    }

    @MainActor
    private func advanceClockFrames(_ count: Int, _ runtime: Runtime) {
        for _ in 0..<count { runtime.advanceOneFrame() }
    }

    @MainActor
    private func clockReading(_ runtime: Runtime) throws -> Int {
        let image = try #require(runtime.video.frame?.full)
        let data = try #require(image.dataProvider?.data) as Data
        let scale = image.width / 256
        let time = try (4...6).map { band in
            // The ARM9 diagnostic draws each BCD byte in a separate RGB555 band.
            let offset = 64 * scale * image.bytesPerRow + (16 + band * 32) * scale * 4
            try #require((160...177).contains(data[offset + 2]))
            let raw = (data[offset] >> 3) | (data[offset + 1] >> 3) << 4
            let bcd = band == 4 ? raw & 0x3f : raw
            return Int(bcd >> 4) * 10 + Int(bcd & 0x0f)
        }
        return time[0] * 3600 + time[1] * 60 + time[2]
    }

    private func clockAdvance(from before: Int, to after: Int) -> Int {
        (after - before + 86_400) % 86_400
    }
}

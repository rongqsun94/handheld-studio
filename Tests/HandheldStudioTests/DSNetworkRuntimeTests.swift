import Foundation
import Testing
@testable import HandheldStudio

extension RuntimeTests {
    @Test @MainActor
    func dsCustomDNSKeepsDefaultSnapshotsAndReplayIdentity() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-ds-dns-\(UUID())", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: folder) }
        let rom = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: ".build/fixtures/quina.nds")
        let paths = StudioPaths(data: folder)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([rom]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { runtime.terminate() }

        try await runtime.openInBackground(game)
        #expect(runtime.dsNetworkDNS == nil)
        try await runtime.saveSnapshot(1)
        let defaultSlot = paths.gameDirectory(game).appending(path: "Slot 1.state")
        let original = try Data(contentsOf: defaultSlot)
        try await runtime.closeInBackground()

        let dns = try #require(DSNetworkDNS("10.64.0.1"))
        try paths.dsSystemProfile.setCustomDNS(dns)
        try await runtime.openInBackground(game)
        #expect(runtime.dsNetworkDNS == dns)
        #expect(runtime.slots.isEmpty)
        try await runtime.saveSnapshot(1)
        let network = try paths.dsSystemProfile.networkWorkingDirectory(for: dns)
        let customSlot = paths.gameDirectory(game).appending(path: "DS Network States/\(network.lastPathComponent)/Slot 1.state")
        let custom = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: customSlot))
        #expect(custom.romID != (try JSONDecoder().decode(Snapshot.self, from: original)).romID)
        #expect(try Data(contentsOf: defaultSlot) == original)

        runtime.togglePause()
        let replay = folder.appending(path: "Custom DNS.hhreplay")
        try await runtime.startInputRecordingInBackground(to: replay)
        runtime.advanceOneFrame()
        try await runtime.stopInputRecordingInBackground()
        #expect(files.fileExists(atPath: replay.path))
        try await runtime.closeInBackground()

        try paths.dsSystemProfile.setCustomDNS(nil)
        try await runtime.openInBackground(game)
        #expect(runtime.dsNetworkDNS == nil)
        #expect(runtime.slots.map(\.id) == [1])
        try await runtime.loadSnapshot(1)
        await #expect(throws: InputReplaySessionIssue.incompatibleRecording) {
            try await runtime.playInputReplayInBackground(from: replay)
        }
        #expect(runtime.inputReplayMode == .idle)
        try await runtime.closeInBackground()

        try paths.dsSystemProfile.setCustomDNS(dns)
        try await runtime.openInBackground(game)
        #expect(runtime.slots.map(\.id) == [1])
        try await runtime.loadSnapshot(1)
        try await runtime.playInputReplayInBackground(from: replay, pausedAfterTransition: true)
        try await runtime.stopInputReplayInBackground()
        #expect(runtime.dsNetworkDNS == dns)
    }
}

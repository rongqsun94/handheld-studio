import Foundation
import Testing
@testable import HandheldStudio

private let microphoneROM = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appending(path: ".build/ds-microphone-fixture/microphone.nds")

@MainActor
private final class FakeDSLiveMicrophone: DSLiveMicrophone {
    private let delayed: Bool
    private var permission: CheckedContinuation<Void, Never>?
    private(set) var reads = 0
    private(set) var stops = 0
    var waitingForPermission: Bool { permission != nil }

    init(delayed: Bool = false) {
        self.delayed = delayed
    }

    func start() async throws {
        if delayed { await withCheckedContinuation { permission = $0 } }
    }

    func takeSamples() throws -> [Int16] {
        reads += 1
        return (0..<806).map { $0 / 32 % 2 == 0 ? 6900 : -6900 }
    }

    func stop() { stops += 1 }

    func permit() {
        permission?.resume()
        permission = nil
    }
}

extension RuntimeTests {
    @Test(.enabled(if: FileManager.default.isReadableFile(atPath: microphoneROM.path)))
    @MainActor
    func dsLiveMicrophoneStopsOnPauseAndCannotResumeAClosedSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HandheldDSMic-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = StudioPaths(data: directory)
        let library = Library(paths: paths)
        let game = try #require(try library.insert([microphoneROM]))
        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }
        try runtime.open(game)
        #expect(runtime.supportsMicrophone)
        #expect(!runtime.dsLiveMicrophoneActive)

        let source = FakeDSLiveMicrophone()
        try await runtime.startDSLiveMicrophone(source)
        for _ in 0..<100 {
            if source.reads > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(runtime.dsLiveMicrophoneActive)
        #expect(source.reads > 0)
        runtime.releaseInput()
        #expect(runtime.dsLiveMicrophoneActive)
        runtime.togglePause()
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(source.stops == 1)
        let finalReadCount = source.reads
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.reads == finalReadCount)

        runtime.togglePause()
        let switchingSource = FakeDSLiveMicrophone()
        try await runtime.startDSLiveMicrophone(switchingSource)
        try runtime.useMicrophoneClip(nil)
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(switchingSource.stops == 1)

        let delayedSource = FakeDSLiveMicrophone(delayed: true)
        let startup = Task { try await runtime.startDSLiveMicrophone(delayedSource) }
        defer { delayedSource.permit() }
        for _ in 0..<100 {
            if delayedSource.waitingForPermission { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(delayedSource.waitingForPermission)
        #expect(runtime.dsLiveMicrophoneStarting)
        try runtime.close()
        try runtime.open(game)
        delayedSource.permit()
        try await startup.value
        #expect(!runtime.dsLiveMicrophoneStarting)
        #expect(!runtime.dsLiveMicrophoneActive)
        #expect(delayedSource.stops == 1)
        #expect(delayedSource.reads == 0)
    }
}

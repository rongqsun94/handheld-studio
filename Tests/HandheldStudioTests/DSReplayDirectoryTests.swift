import Foundation
import Testing
@testable import HandheldStudio

struct DSReplayDirectoryTests {
    @Test
    func rejectsASystemLinkBeforeOpeningTheIsolatedCore() throws {
        let files = FileManager.default
        let source = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: source, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: source) }
        let system = source.appending(path: "System")
        let saves = source.appending(path: "Saves")
        try files.createDirectory(at: system, withIntermediateDirectories: false)
        try files.createDirectory(at: saves, withIntermediateDirectories: false)
        let liveFile = source.appending(path: "Live firmware.bin")
        let original = Data([3, 1, 4])
        try original.write(to: liveFile)
        try files.createSymbolicLink(at: system.appending(path: "firmware.bin"), withDestinationURL: liveFile)

        let isolated = try DSReplayDirectory()
        defer { isolated.remove() }
        #expect(throws: InputReplaySessionIssue.dsSymlink) {
            try isolated.populate(from: system, saves: saves)
        }
        #expect(try Data(contentsOf: liveFile) == original)
        #expect(!files.fileExists(atPath: isolated.saves.path))
        isolated.remove()
        #expect(!files.fileExists(atPath: isolated.system.deletingLastPathComponent().path))
    }
}

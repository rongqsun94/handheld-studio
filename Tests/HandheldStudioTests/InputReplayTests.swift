import CryptoKit
import Foundation
import Testing
@testable import HandheldStudio

@Test func replayAlertsDistinguishFileAndSessionFailures() {
    let malformed: any Error = InputReplay.Issue.malformed
    let incompatible: any Error = InputReplaySessionIssue.incompatibleRecording
    let recovery: any Error = InputReplaySessionIssue.cannotRecoverProgress

    #expect(RuntimeAlerts.message(for: malformed) == "输入回放文件格式无效。")
    #expect(RuntimeAlerts.message(for: incompatible) == "此回放需要相同的游戏文件、内核版本和运行设置。")
    #expect(RuntimeAlerts.message(for: recovery).contains("已保留开始回放前的游戏内存档。"))
    let systemFailure: any Error = POSIXError(.ENOENT)
    #expect(RuntimeAlerts.message(for: systemFailure) == systemFailure.localizedDescription)
}

@Test func inputReplayRoundTripsCompressedRunsAndFrameDigest() throws {
    let folder = try makeReplayTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let destination = folder.appendingPathComponent("Recording.\(InputReplay.pathExtension)")
    let idle = InputReplay.Frame(buttons: 0, touchX: 0, touchY: 0, touchDown: false)
    let held = InputReplay.Frame(buttons: 0x108, touchX: -147, touchY: 2080, touchDown: true)
    let state = Data([0, 255, 30, 1, 0, 19])
    let memory: [UInt32: Data] = [0: Data([1, 2, 3]), 1: Data([4, 5])]
    var recording = try InputReplay(coreID: "test core", romID: "game/BIOS profile", initialState: state,
                                    initialMemory: memory)
    for _ in 0..<60 { _ = recording.append(idle) }
    _ = recording.append(held)
    _ = recording.append(held)
    recording.finalFrameDigest = Data(SHA256.hash(data: Data("final frame".utf8)))
    try recording.write(to: destination)

    let result = try InputReplay.read(from: destination)
    #expect(result.coreID == recording.coreID)
    #expect(result.romID == recording.romID)
    #expect(result.initialState == state)
    #expect(result.initialMemory == memory)
    #expect(result.finalFrameDigest == recording.finalFrameDigest)
    #expect(result.frameCount == 62)
    #expect(try Data(contentsOf: destination).count == 171)
    var cursor = result.makeCursor()
    for _ in 0..<60 { #expect(cursor.next() == idle) }
    #expect(cursor.remainingFrames == 2)
    #expect(cursor.next() == held)
    #expect(cursor.next() == held)
    #expect(cursor.next() == nil)
    #expect(cursor.remainingFrames == 0)
}

@Test func inputReplayRejectsCorruptPayloadAndInvalidRunsWithAValidChecksum() throws {
    let folder = try makeReplayTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let destination = folder.appendingPathComponent("Recording.hhreplay")
    var recording = try InputReplay(coreID: "a", romID: "b", initialState: Data([7]))
    recording.append(.init(buttons: 1, touchX: 0, touchY: 0, touchDown: false))
    try recording.write(to: destination)
    let original = try Data(contentsOf: destination)

    var corrupt = original
    corrupt[30] ^= 1  // First state byte after the header and the two one-byte identifiers.
    try corrupt.write(to: destination)
    #expect(throws: InputReplay.Issue.integrityFailure) { try InputReplay.read(from: destination) }

    var badRun = Data(original.dropLast(SHA256.byteCount))
    badRun[31] = 0  // Zero-length run with the advertised total of one frame.
    let checksum = SHA256.hash(data: badRun)
    badRun.append(contentsOf: checksum)
    try badRun.write(to: destination)
    #expect(throws: InputReplay.Issue.malformed) { try InputReplay.read(from: destination) }

    var changed = try InputReplay(coreID: "a", romID: "b", initialState: Data([7]), initialMemory: [0: Data([3])])
    changed.append(.init(buttons: 1, touchX: 0, touchY: 0, touchDown: false))
    try changed.write(to: destination)
    var badMemory = try Data(Data(contentsOf: destination).dropLast(SHA256.byteCount))
    badMemory[33] = 2  // Unsupported memory ID after the two-byte memory count.
    let memoryChecksum = SHA256.hash(data: badMemory)
    badMemory.append(contentsOf: memoryChecksum)
    try badMemory.write(to: destination)
    #expect(throws: InputReplay.Issue.invalidMemory) { try InputReplay.read(from: destination) }
}

@Test func inputReplayEnforcesFrameAndFileLimitsWithoutReplacingAValidExport() throws {
    let folder = try makeReplayTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let destination = folder.appendingPathComponent("Recording.hhreplay")
    var recording = try InputReplay(coreID: "a", romID: "b", initialState: Data([1]))
    #expect(throws: InputReplay.Issue.empty) { try recording.write(to: destination) }
    let idle = InputReplay.Frame(buttons: 0, touchX: 0, touchY: 0, touchDown: false)
    for _ in 0..<InputReplay.maximumFrames { _ = recording.append(idle) }
    #expect(recording.frameCount == InputReplay.maximumFrames)
    let exceededLimit = recording.append(idle)
    #expect(!exceededLimit)
    try recording.write(to: destination)
    #expect(try InputReplay.read(from: destination).initialMemory.isEmpty)
    let original = try Data(contentsOf: destination)
    recording.finalFrameDigest = Data([0])
    #expect(throws: InputReplay.Issue.malformed) { try recording.write(to: destination) }
    #expect(try Data(contentsOf: destination) == original)

    let file = try FileHandle(forWritingTo: destination)
    try file.truncate(atOffset: 128 * 1024 * 1024)
    try file.close()
    #expect(throws: InputReplay.Issue.tooLarge) { try InputReplay.read(from: destination) }
}

@Test func inputReplaySupportsLargeCartridgeSavesAtTheMemoryLimit() throws {
    let folder = try makeReplayTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let destination = folder.appendingPathComponent("Recording.hhreplay")
    let state = Data([1])
    let save = Data(repeating: 85, count: 8 * 1024 * 1024)
    var recording = try InputReplay(coreID: "a", romID: "b", initialState: state, initialMemory: [0: save])
    recording.append(.init(buttons: 0, touchX: 0, touchY: 0, touchDown: false))
    try recording.write(to: destination)
    #expect(try InputReplay.read(from: destination).initialMemory[0] == save)

    var oversized = save
    oversized.append(0)
    #expect(throws: InputReplay.Issue.invalidMemory) {
        try InputReplay(coreID: "a", romID: "b", initialState: state, initialMemory: [0: oversized])
    }
}

private func makeReplayTestFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("InputReplayTests-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

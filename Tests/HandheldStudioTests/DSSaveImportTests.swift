import Foundation
import Testing
@testable import HandheldStudio

private let flashSize = 512 * 1024
private let probeAddress = 0x065432

struct DSSaveImportTests {
    @Test
    func rawAndDeSmuMEKeepCartridgeBytes() throws {
        var raw = Data(repeating: 0xFF, count: flashSize)
        raw[probeAddress] = 0x5E
        #expect(try DSSaveImport.decode(raw, expectedSize: flashSize) == raw)
        let native = dsv(raw, written: probeAddress + 1)
        #expect(try DSSaveImport.decode(native, expectedSize: flashSize) == raw)

        let padded = raw + Data(repeating: 0xFF, count: flashSize)
        #expect(try DSSaveImport.decode(dsv(padded, written: probeAddress + 1), expectedSize: flashSize) == raw)
        let short = dsv(Data([0x13]) + Data(repeating: 0xFF, count: 511), written: 1)
        #expect(try DSSaveImport.decode(short, expectedSize: flashSize) ==
                Data([0x13]) + Data(repeating: 0xFF, count: flashSize - 1))

        var unsupported = native
        unsupported[unsupported.count - 20] = 1
        #expect(throws: StudioError.self) { try DSSaveImport.decode(unsupported, expectedSize: flashSize) }
        let dirtyTail = padded.dropLast() + Data([0x7E])
        #expect(throws: StudioError.self) {
            try DSSaveImport.decode(dsv(dirtyTail, written: probeAddress + 1), expectedSize: flashSize)
        }
    }

    @Test
    func noCashAcceptsUncompressedAndCheckedRunLengthData() throws {
        let payload = Data([0x91, 0, 0x82, 0x25, 0x25]) + Data(repeating: 0xFF, count: 15)
        let packed = Data([3, 0x91, 0, 0x82, 0x82, 0x25, 0x80, 0xFF, 15, 0, 0])
        let uncompressed = noCash(payload)
        let compressed = noCash(packed, unpacked: payload.count)
        for wrapped in [uncompressed, compressed] {
            #expect(try DSSaveImport.decode(wrapped, expectedSize: payload.count) == payload)
        }
        #expect(throws: StudioError.self) {
            try DSSaveImport.decode(compressed.dropLast(), expectedSize: payload.count)
        }
        #expect(throws: StudioError.self) {
            try DSSaveImport.decode(noCash(packed, unpacked: payload.count - 1), expectedSize: payload.count)
        }
        #expect(throws: StudioError.self) {
            try DSSaveImport.decode(compressed, expectedSize: 4)
        }
    }
}

extension RuntimeTests {
    @Test(arguments: [DSResolution.native, .triple]) @MainActor
    func importedDSBatteryReachesTheRunningCartridge(_ resolution: DSResolution) throws {
        let paths = StudioPaths(data: FileManager.default.temporaryDirectory
            .appending(path: "handheld-ds-save-test-\(UUID())", directoryHint: .isDirectory))
        if resolution != .native, (try? paths.core(DSResolution.coreName)) == nil { return }
        let files = FileManager.default
        try files.createDirectory(at: paths.data, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: paths.data) }
        let generator = URL(fileURLWithPath: files.currentDirectoryPath).appending(path: "Tests/build-ds-save-fixture.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [generator.path, paths.data.path]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)

        let library = Library(paths: paths)
        let rom = paths.data.appending(path: "Save Readback Probe.nds")
        let imported = try #require(try library.insert([rom]))
        try library.setDSResolution(resolution, for: imported)
        let game = try #require(library.selection)
        let live = paths.dsBatteryURL(game)
        let backup = live.deletingLastPathComponent().appending(path: "Before import.sav")
        try files.createDirectory(at: live.deletingLastPathComponent(), withIntermediateDirectories: true)
        var original = Data(repeating: 0xFF, count: flashSize)
        original[probeAddress] = 0x31
        try original.write(to: live)

        let runtime = Runtime(paths: paths)
        runtime.muted = true
        defer { try? runtime.close() }
        try runtime.open(game)
        runtime.togglePause()

        var raw = original
        raw[probeAddress] = 0x5E
        let source = paths.data.appending(path: "DeSmuME.dsv")
        let wrapped = dsv(raw, written: probeAddress + 1)
        try wrapped.dropLast().write(to: source)
        #expect(throws: StudioError.self) { try runtime.importSave(from: source) }
        #expect(try Data(contentsOf: live) == original)
        #expect(!files.fileExists(atPath: backup.path))
        try wrapped.write(to: source)

        try runtime.importSave(from: source)
        #expect(try Data(contentsOf: backup) == original)
        #expect(try Data(contentsOf: source) == wrapped)
        try verifyGuestReadback(runtime, files: paths.gameDirectory(game), byte: 0x5E)
        try runtime.close()
        #expect(try Data(contentsOf: live) == raw)
        try runtime.open(game)
        runtime.togglePause()
        try verifyGuestReadback(runtime, files: paths.gameDirectory(game), byte: 0x5E)
    }

    @MainActor
    private func verifyGuestReadback(_ runtime: Runtime, files: URL, byte: UInt8) throws {
        for _ in 0..<6 { runtime.advanceOneFrame() }
        try runtime.saveSnapshot(1)
        let snapshot = try JSONDecoder().decode(Snapshot.self,
                                               from: Data(contentsOf: files.appending(path: "Slot 1.state")))
        // The guest records the SPI ID, the byte before and after its read, and SLT1 into its RAM.
        let result = Data([0, 0, 0, 0, byte, 0, 0, 0, byte, 0, 0, 0, 0x53, 0x4C, 0x54, 0x31])
        #expect(snapshot.bytes.range(of: result) != nil)
    }
}

private func word(_ value: Int) -> Data {
    var littleEndian = UInt32(value).littleEndian
    return withUnsafeBytes(of: &littleEndian) { Data($0) }
}

private func dsv(_ payload: Data, written: Int) -> Data {
    payload + Data("|<--Snip above here to create a raw sav by excluding this DeSmuME savedata footer:".utf8) +
        [written, payload.count, 6, 3, payload.count, 0].map(word).reduce(Data(), +) +
        Data("|-DESMUME SAVE-|".utf8)
}

private func noCash(_ payload: Data, unpacked: Int? = nil) -> Data {
    var header = Data("NocashGbaBackupMediaSavDataFile".utf8) + Data([0x1A])
    header.append(Data(repeating: 0, count: 0x20))
    header.append(Data("SRAM".utf8))
    header.append(word(unpacked == nil ? 0 : 1))
    header.append(word(payload.count))
    if let unpacked { header.append(word(unpacked)) }
    return header + payload
}

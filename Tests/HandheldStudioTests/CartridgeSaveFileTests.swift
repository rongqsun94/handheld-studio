import Darwin
import Foundation
import StudioCoreSupport
import Testing

struct CartridgeSaveFileTests {
    @Test
    func distinguishesMissingInvalidAndEmptyFiles() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")

        #expect(try CartridgeSaveFile.readIfPresent(save) { $0 <= 4 } == nil)
        #expect(throws: CartridgeSaveFile.Issue.invalidFile) {
            try CartridgeSaveFile.readIfPresent(folder) { $0 <= 4 }
        }
        try Data().write(to: save)
        #expect(try CartridgeSaveFile.readIfPresent(save) { $0 <= 4 } == Data())
        #expect(throws: CartridgeSaveFile.Issue.invalidLength) {
            try CartridgeSaveFile.readIfPresent(save) { (1...4).contains($0) }
        }
        #expect(throws: POSIXError(.ENOTDIR)) {
            try CartridgeSaveFile.readIfPresent(save.appending(path: "Child.sav")) { $0 <= 4 }
        }
    }

    @Test
    func measuresSymbolicLinkTargetsOnlyWhenFollowingIsEnabled() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        let alias = folder.appending(path: "Alias.sav")
        let data = Data([1, 2, 3, 4])
        try data.write(to: save)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: save)

        #expect(throws: CartridgeSaveFile.Issue.invalidFile) {
            try CartridgeSaveFile.readIfPresent(alias) { $0 == data.count }
        }
        #expect(try CartridgeSaveFile.readIfPresent(alias, followsSymbolicLinks: true) { $0 == data.count } == data)
        #expect(throws: CartridgeSaveFile.Issue.invalidLength) {
            try CartridgeSaveFile.readIfPresent(alias, followsSymbolicLinks: true) { $0 < data.count }
        }
        try FileManager.default.removeItem(at: save)
        #expect(throws: CartridgeSaveFile.Issue.invalidFile) {
            try CartridgeSaveFile.readIfPresent(alias) { $0 == data.count }
        }
        #expect(try CartridgeSaveFile.readIfPresent(alias, followsSymbolicLinks: true) { $0 == data.count } == nil)
    }

    @Test(arguments: [1, 3])
    func detectsSizeChangesOnTheOpenedDescriptor(newLength: Int) throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        try Data([1, 2]).write(to: save)
        let writer = try FileHandle(forWritingTo: save)
        defer { try? writer.close() }

        #expect(throws: CartridgeSaveFile.Issue.changed) {
            try CartridgeSaveFile.readIfPresent(save) { length in
                #expect(length == 2)
                #expect(Darwin.ftruncate(writer.fileDescriptor, off_t(newLength)) == 0)
                return length == 2
            }
        }
    }

    @Test
    func keepsReadingTheOpenedFileAfterItsPathIsReplaced() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        let replacement = folder.appending(path: "Replacement.sav")
        let originalBytes = Data([1, 2])
        let newBytes = Data([3, 4])
        try originalBytes.write(to: save)
        try newBytes.write(to: replacement)

        let bytes = try CartridgeSaveFile.readIfPresent(save) { length in
            #expect(Darwin.rename(replacement.path, save.path) == 0)
            return length == originalBytes.count
        }
        #expect(bytes == originalBytes)
        #expect(try Data(contentsOf: save) == newBytes)
    }

    @Test
    func rejectsInPlaceEditsThatKeepTheSameLength() throws {
        let folder = try Self.makeFolder()
        let files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        try Data([1, 2]).write(to: save)
        let writer = try FileHandle(forWritingTo: save)
        defer { try? writer.close() }

        #expect(throws: CartridgeSaveFile.Issue.changed) {
            try CartridgeSaveFile.readIfPresent(save) { length in
                #expect(throws: Never.self) {
                    try writer.write(contentsOf: Data([3, 4]))
                    try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: save.path)
                }
                return length == 2
            }
        }
    }

    @Test
    func rejectsFilesOverTheCoreLimitBeforeCheckingTheirFormat() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        try Data().write(to: save)
        let writer = try FileHandle(forWritingTo: save)
        defer { try? writer.close() }
        try writer.truncate(atOffset: UInt64(CoreSessionData.maximumBytes) + 1)

        #expect(throws: CartridgeSaveFile.Issue.invalidLength) {
            try CartridgeSaveFile.readIfPresent(save) { _ in
                Issue.record("The reader consulted the format predicate for an oversized file")
                return true
            }
        }
    }

    @Test
    func batteryRestoreRejectsIncompatibleLengthsAndNonErasedPadding() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        let nativeSize = 8 * 1024
        let native = CartridgeSaveRestore(expectedSize: nativeSize, isGameBoyAdvance: true)
        let noMemory = CartridgeSaveRestore(expectedSize: 0, isGameBoyAdvance: false)
        #expect(try noMemory.readIfPresent(save) == nil)

        try Data().write(to: save)
        #expect(throws: CartridgeSaveFile.Issue.invalidLength) { try native.readIfPresent(save) }
        try Data([0x42]).write(to: save)
        #expect(throws: CartridgeSaveRestore.Issue.incompatibleMemory) { try native.readIfPresent(save) }
        #expect(throws: CartridgeSaveRestore.Issue.incompatibleMemory) { try noMemory.readIfPresent(save) }

        var flash = Data(repeating: 0xff, count: ClassicBattery.gbaLinkSize)
        flash[0] = 0x42
        try flash.write(to: save)
        let padded = try #require(try native.readIfPresent(save))
        #expect(padded.stored == flash)
        #expect(padded.gbaClock == nil)

        flash[nativeSize] = 0x42
        try flash.write(to: save)
        #expect(throws: CartridgeSaveRestore.Issue.incompatibleMemory) { try native.readIfPresent(save) }
        #expect(try Data(contentsOf: save) == flash)
    }

    @Test
    func batteryRestoreKeepsTheStoredBytesAndDesktopClockTrailer() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let save = folder.appending(path: "Game.sav")
        let size = ClassicBattery.gbaLinkSize
        let restore = CartridgeSaveRestore(expectedSize: size, isGameBoyAdvance: true)
        let shortSave = Data(repeating: 0x6d, count: 32 * 1024)
        try shortSave.write(to: save)
        let short = try #require(try restore.readIfPresent(save))
        #expect(short.stored == shortSave)
        #expect(short.gbaClock == nil)

        let clock = Data(repeating: 0x57, count: ClassicBattery.gbaClockSize)
        let desktop = ClassicBattery.gbaSave(Data(repeating: 0x81, count: size), clock: clock)
        try desktop.write(to: save)
        let clocked = try #require(try restore.readIfPresent(save))
        #expect(clocked.stored == desktop)
        #expect(clocked.gbaClock == clock)
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "handheld-cartridge-read-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}

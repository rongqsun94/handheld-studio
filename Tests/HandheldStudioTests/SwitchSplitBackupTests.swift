import Foundation
import Testing
@testable import HandheldStudio

@Test
func switchSplitBackupDiscoversLegacySiblingsFromAnyPart() throws {
    let root = try splitBackupDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    for (filename, names) in [
        ("Card.xci", ["Card.xc0", "Card.xc1"]),
        ("Slot.nsp", ["Slot.ns0", "Slot.ns1"]),
        ("Package.nsp", ["Package.nsp.00", "Package.nsp.01"]),
        ("Dotted.XCI", ["Dotted.XCI.00", "Dotted.XCI.01"])
    ] {
        let zero = root.appending(path: names[0])
        let one = root.appending(path: names[1])
        try Data([1, 2, 3]).write(to: zero)
        try Data([4]).write(to: one)
        let resolved = try SwitchSplitBackup.resolve(one)
        let backup = try #require(resolved)
        let first = try SwitchSplitBackup.resolve(zero)
        #expect(backup.identifier == first?.identifier)
        #expect(backup.filename == filename)
        #expect(backup.parts.map(\.url.lastPathComponent) == names)
        #expect(backup.parts.map(\.size) == [3, 1])
        #expect(backup.totalSize == 4)
    }
}

@Test
func switchSplitBackupAcceptsFoldersAndNumbersOverNinetyNine() throws {
    let root = try splitBackupDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Archive.xci", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for index in 0...100 {
        try Data([UInt8(index)]).write(to: folder.appending(path: String(format: "%02d", index)))
    }
    try Data([0]).write(to: folder.appending(path: "README.txt"))
    let resolved = try SwitchSplitBackup.resolve(folder)
    let backup = try #require(resolved)
    #expect(backup.filename == "Archive.xci")
    #expect(backup.totalSize == 101)
    #expect(backup.parts.suffix(3).map(\.url.lastPathComponent) == ["98", "99", "100"])
    let selected = try SwitchSplitBackup.resolve(folder.appending(path: "100"))
    #expect(selected?.identifier == backup.identifier)
    let unpacked = root.appending(path: "Loose.nsp")
    try Data([1]).write(to: unpacked)
    #expect(try SwitchSplitBackup.resolve(unpacked) == nil)
}

@Test
func switchSplitBackupRejectsMissingDuplicateEmptyAndLinkedParts() throws {
    let root = try splitBackupDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "Incomplete.nsp", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let zero = folder.appending(path: "00")
    let one = folder.appending(path: "01")
    let two = folder.appending(path: "02")
    try Data([1]).write(to: zero)
    try Data([3]).write(to: two)
    do {
        _ = try SwitchSplitBackup.resolve(two)
        Issue.record("Expected missing part 01")
    } catch {
        #expect(error.localizedDescription.contains("01"))
    }
    try Data().write(to: one)
    #expect(throws: (any Error).self) { try SwitchSplitBackup.resolve(folder) }
    try FileManager.default.removeItem(at: one)
    try FileManager.default.createSymbolicLink(at: one, withDestinationURL: zero)
    #expect(throws: (any Error).self) { try SwitchSplitBackup.resolve(folder) }
    try FileManager.default.removeItem(at: one)
    try Data([2]).write(to: one)
    try Data([4]).write(to: folder.appending(path: "001"))
    #expect(throws: (any Error).self) { try SwitchSplitBackup.resolve(folder) }
}

private func splitBackupDirectory() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SplitBackup-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

import Foundation
import ROMCatalog
import Testing
@testable import HandheldStudio

@Test
func dsProfilesKeepSourceImagesAndReuseTheirOwnWorkingCopies() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "DSSystemTest-\(UUID())")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let paths = StudioPaths(data: root)
    let profile = paths.dsSystemProfile
    try files.createDirectory(at: paths.system, withIntermediateDirectories: true)

    let loose = paths.system.appending(path: "firmware.bin")
    var firmware = Data(repeating: 0, count: 128 * 1024)
    firmware.replaceSubrange(8..<12, with: "MAC0".utf8)
    firmware[0x1d] = 0x20
    firmware[0x1e] = 0xff
    firmware[0x1f] = 0xff
    firmware[0x20] = 0xc0
    firmware[0x21] = 0x3f
    try firmware.write(to: loose)
    let wfc = paths.system.appending(path: "melonDS DS/wfcsettings.bin")
    try files.createDirectory(at: wfc.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0xa5, count: 2304).write(to: wfc)

    let legacyWork = try profile.workingDirectory()
    let workingFirmware = legacyWork.appending(path: "firmware.bin")
    #expect(try Data(contentsOf: workingFirmware) == firmware)
    #expect(try Data(contentsOf: legacyWork.appending(path: "melonDS DS/wfcsettings.bin")) == Data(contentsOf: wfc))
    var modified = firmware
    modified[100] ^= 0xff
    try modified.write(to: workingFirmware)
    #expect(try profile.workingDirectory() == legacyWork)
    #expect(try Data(contentsOf: workingFirmware) == modified)
    #expect(try Data(contentsOf: loose) == firmware)

    let originals = root.appending(path: "Console Backup")
    try files.createDirectory(at: originals, withIntermediateDirectories: true)
    let selected = originals.appending(path: "Renamed DS Firmware.bin")
    try firmware.write(to: selected)
    try Data(repeating: 0x17, count: 16 * 1024).write(to: originals.appending(path: "bios7.bin"))
    try Data(repeating: 0x19, count: 4 * 1024).write(to: originals.appending(path: "bios9.bin"))
    #expect(DSSystemImages(folder: originals).isComplete)
    try profile.install(from: originals)
    let installedWork = try profile.workingDirectory()
    #expect(installedWork != legacyWork)
    #expect(try Data(contentsOf: installedWork.appending(path: "firmware.bin")) == firmware)
    #expect(try Data(contentsOf: installedWork.appending(path: "bios7.bin")) == Data(repeating: 0x17, count: 16 * 1024))
    try modified.write(to: installedWork.appending(path: "firmware.bin"))
    #expect(try Data(contentsOf: profile.sourceFolder.appending(path: "firmware.bin")) == firmware)
    #expect(try Data(contentsOf: selected) == firmware)
    #expect(try profile.workingDirectory() == installedWork)

    try profile.setUseBuiltIn(true)
    #expect(paths.dsSystemProfile.usesBuiltIn)
    #expect(profile.selectedImages == nil)
    #expect(try profile.workingDirectory().lastPathComponent == "Built-In")
    #expect(try Data(contentsOf: profile.sourceFolder.appending(path: "firmware.bin")) == firmware)
    try profile.setUseBuiltIn(false)
    #expect(!profile.usesBuiltIn)
    #expect(try profile.workingDirectory() == installedWork)
    #expect(try Data(contentsOf: installedWork.appending(path: "firmware.bin")) == modified)
}

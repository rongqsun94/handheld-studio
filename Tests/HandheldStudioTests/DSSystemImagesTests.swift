import Foundation
import ROMCatalog
import Testing

@Test
func dsBootIssueDistinguishesMissingImagesFromAnUnreadableSecureArea() {
    #expect(DSBootIssue(coreDiagnostic: "The loaded ROM is encrypted and needs native NDS BIOS files, but they're not loaded.")
            == .missingSystemFiles)
    #expect(DSBootIssue(coreDiagnostic: "The Nintendo DS cartridge secure area could not be decoded.")
            == .unreadableSecureArea)
    #expect(DSBootIssue(coreDiagnostic: "The NDS firmware could not be opened.") == nil)
}

@Test
func dsSystemImagesFallsBackFromInvalidPreferredBIOSAndFindsRenamedFirmware() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "DSSystemImages-\(UUID())")
    let preferred = folder.appending(path: "melonDS DS")
    try files.createDirectory(at: preferred, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    let preferredBIOS = preferred.appending(path: "bios7.bin")
    let rootBIOS = folder.appending(path: "bios7.bin")
    try Data([0]).write(to: preferredBIOS)
    let bios7 = Data(repeating: 0x11, count: 16 * 1024)
    try bios7.write(to: rootBIOS)
    let bios9 = Data(repeating: 0x22, count: 4 * 1024)
    try bios9.write(to: preferred.appending(path: "bios9.bin"))

    // Generated test data carries just the profile fields required for discovery.
    var ntr = Data(repeating: 0, count: 128 * 1024)
    ntr.replaceSubrange(8..<12, with: "MAC1".utf8)
    ntr[0x1d] = 0x20
    ntr[0x1e] = 0xff
    ntr[0x1f] = 0xff
    ntr[0x20] = 0xc0
    ntr[0x21] = 0x3f
    let renamed = preferred.appending(path: "my handheld's profile.bin")
    try ntr.write(to: renamed)
    var twl = ntr
    twl[0x1d] = 0x57
    try twl.write(to: folder.appending(path: "firmware.bin"))
    var backup = ntr
    backup[1] = 0x41
    try backup.write(to: preferred.appending(path: "backup.bak"))

    let images = DSSystemImages(folder: folder)
    #expect(images.isComplete)
    #expect(try images.readAvailable() == [.bios7: bios7, .bios9: bios9, .firmware: ntr])

    try Data([9]).write(to: rootBIOS)
    #expect(throws: (any Error).self) { try images.readAvailable() }
    #expect(DSSystemImages(folder: folder).status(.bios7) == .invalid)
    try files.removeItem(at: preferredBIOS)
    try files.removeItem(at: rootBIOS)
    #expect(DSSystemImages(folder: folder).status(.bios7) == .missing)

    ntr[0x20] = 0
    ntr[0x21] = 0
    try ntr.write(to: renamed)
    try files.removeItem(at: folder.appending(path: "firmware.bin"))
    #expect(DSSystemImages(folder: folder).status(.firmware) == .invalid)
}

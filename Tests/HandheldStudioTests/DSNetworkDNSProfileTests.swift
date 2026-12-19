import Foundation
import Testing
@testable import HandheldStudio

@Test
func dsNetworkDNSPersistsCanonicalAddressAndCanBeDisabled() throws {
    let folder = try dsNetworkTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let profile = DSSystemProfile(system: folder)
    let address = try #require(DSNetworkDNS(" 010.064.000.001\n"))
    #expect(address.address == "10.64.0.1")
    #expect(DSNetworkDNS("127.0.0.1")?.address == "127.0.0.1")
    for invalid in ["", "1.2.3", "1..2.3", "1.2.3.4.", "1.2.3.256", "1.2.3.0001", "1.2.+3.4",
                    "1.2. 3.4", "1.2.３.4", "1.2.3.4:53", "2001:db8::1", "0.0.0.0", "255.255.255.255"] {
        #expect(DSNetworkDNS(invalid) == nil)
    }

    #expect(profile.customDNS == nil)
    try profile.setCustomDNS(address)
    #expect(DSSystemProfile(system: folder).customDNS == address)
    let changed = try #require(DSNetworkDNS("192.168.1.1"))
    try profile.setCustomDNS(changed)
    #expect(DSSystemProfile(system: folder).customDNS == changed)
    try profile.setCustomDNS(nil)
    #expect(DSSystemProfile(system: folder).customDNS == nil)
}

@Test
func dsNetworkProfilesIsolateModifiedFirmwareAndWiFiByAddressAndSystemImages() throws {
    let files = FileManager.default
    let folder = try dsNetworkTestFolder()
    defer { try? files.removeItem(at: folder) }
    let profile = DSSystemProfile(system: folder)
    let initialFirmware = dsNetworkTestFirmware(0x11)
    let selected = folder.appending(path: "firmware.bin")
    try initialFirmware.write(to: selected)

    let ordinary = try profile.workingDirectory()
    let ordinaryFirmware = dsNetworkTestFirmware(0x22)
    try ordinaryFirmware.write(to: ordinary.appending(path: "firmware.bin"))
    let wifi = Data(repeating: 0x33, count: 2304)
    let wifiPath = "melonDS DS/wfcsettings.bin"
    try files.createDirectory(at: ordinary.appending(path: "melonDS DS"), withIntermediateDirectories: true)
    try wifi.write(to: ordinary.appending(path: wifiPath))

    let firstDNS = try #require(DSNetworkDNS("10.64.0.1"))
    let secondDNS = try #require(DSNetworkDNS("10.64.0.2"))
    let first = try profile.networkWorkingDirectory(for: firstDNS)
    #expect(first != ordinary)
    #expect(first.lastPathComponent.hasSuffix("-DNS-10.64.0.1"))
    #expect(try Data(contentsOf: first.appending(path: "firmware.bin")) == ordinaryFirmware)
    #expect(try Data(contentsOf: first.appending(path: wifiPath)) == wifi)
    let changedFirmware = dsNetworkTestFirmware(0x44)
    let changedWifi = Data(repeating: 0x55, count: 2304)
    try changedFirmware.write(to: first.appending(path: "firmware.bin"))
    try changedWifi.write(to: first.appending(path: wifiPath))
    #expect(try profile.networkWorkingDirectory(for: firstDNS) == first)
    #expect(try Data(contentsOf: first.appending(path: "firmware.bin")) == changedFirmware)
    #expect(try Data(contentsOf: first.appending(path: wifiPath)) == changedWifi)

    let second = try profile.networkWorkingDirectory(for: secondDNS)
    #expect(second != first)
    #expect(try Data(contentsOf: second.appending(path: "firmware.bin")) == ordinaryFirmware)
    #expect(try Data(contentsOf: second.appending(path: wifiPath)) == wifi)
    #expect(try Data(contentsOf: ordinary.appending(path: "firmware.bin")) == ordinaryFirmware)
    #expect(try Data(contentsOf: ordinary.appending(path: wifiPath)) == wifi)
    #expect(try Data(contentsOf: selected) == initialFirmware)

    let originalBackup = folder.appending(path: "New console backup")
    try files.createDirectory(at: originalBackup, withIntermediateDirectories: true)
    let backupFirmware = dsNetworkTestFirmware(0x66)
    try backupFirmware.write(to: originalBackup.appending(path: "firmware.bin"))
    try Data(repeating: 0x77, count: 16 * 1024).write(to: originalBackup.appending(path: "bios7.bin"))
    try Data(repeating: 0x88, count: 4 * 1024).write(to: originalBackup.appending(path: "bios9.bin"))
    try profile.install(from: originalBackup)

    let newSystem = try profile.networkWorkingDirectory(for: firstDNS)
    #expect(newSystem != first)
    #expect(newSystem.lastPathComponent.hasSuffix("-DNS-10.64.0.1"))
    #expect(try Data(contentsOf: newSystem.appending(path: "firmware.bin")) == backupFirmware)
    #expect(try Data(contentsOf: newSystem.appending(path: "bios7.bin")) == Data(repeating: 0x77, count: 16 * 1024))
    #expect(try Data(contentsOf: first.appending(path: wifiPath)) == changedWifi)
    try changedFirmware.write(to: newSystem.appending(path: "firmware.bin"))
    #expect(try Data(contentsOf: profile.sourceFolder.appending(path: "firmware.bin")) == backupFirmware)
    #expect(try Data(contentsOf: originalBackup.appending(path: "firmware.bin")) == backupFirmware)
}

@Test
func dsNetworkProfileCopiesLegacyBuiltInWiFiWithoutCreatingOrdinaryProfile() throws {
    let files = FileManager.default
    let folder = try dsNetworkTestFolder()
    defer { try? files.removeItem(at: folder) }
    let profile = DSSystemProfile(system: folder)
    let legacyWifi = folder.appending(path: "melonDS DS/wfcsettings.bin")
    let ordinary = folder.appending(path: "Nintendo DS/Runtime/Built-In")
    try files.createDirectory(at: legacyWifi.deletingLastPathComponent(), withIntermediateDirectories: true)
    let wifi = Data(repeating: 0x55, count: 2304)
    try wifi.write(to: legacyWifi)

    let dns = try #require(DSNetworkDNS("10.64.0.1"))
    let network = try profile.networkWorkingDirectory(for: dns)
    #expect(network.lastPathComponent == "Built-In-DNS-10.64.0.1")
    #expect(try Data(contentsOf: network.appending(path: "melonDS DS/wfcsettings.bin")) == wifi)
    #expect(!files.fileExists(atPath: ordinary.path))
    #expect(try Data(contentsOf: legacyWifi) == wifi)
}

@Test
func dsNetworkProfilesReuseTheMatchingFirmwareLanguageWithoutMixingPlayerProfiles() throws {
    let files = FileManager.default
    let folder = try dsNetworkTestFolder()
    defer { try? files.removeItem(at: folder) }
    let profile = DSSystemProfile(system: folder)
    let original = dsNetworkTestFirmware(0x11)
    let defaultFirmware = dsNetworkTestFirmware(0x22)
    let japaneseFirmware = dsNetworkTestFirmware(0x33)
    let wifiPath = "melonDS DS/wfcsettings.bin"
    let defaultWiFi = Data(repeating: 0x44, count: 2304)
    let japaneseWiFi = Data(repeating: 0x55, count: 2304)
    let source = folder.appending(path: "firmware.bin")
    try original.write(to: source)

    let ordinary = try profile.workingDirectory()
    try defaultFirmware.write(to: ordinary.appending(path: "firmware.bin"))
    try files.createDirectory(at: ordinary.appending(path: "melonDS DS"), withIntermediateDirectories: true)
    try defaultWiFi.write(to: ordinary.appending(path: wifiPath))
    let japanese = try profile.workingDirectory(language: .japanese)
    #expect(japanese.lastPathComponent.hasSuffix("-Language-ja"))
    #expect(try Data(contentsOf: japanese.appending(path: "firmware.bin")) == defaultFirmware)
    #expect(try Data(contentsOf: japanese.appending(path: wifiPath)) == defaultWiFi)
    try japaneseFirmware.write(to: japanese.appending(path: "firmware.bin"))
    try japaneseWiFi.write(to: japanese.appending(path: wifiPath))

    let dns = try #require(DSNetworkDNS("10.64.0.1"))
    let network = try profile.networkWorkingDirectory(for: dns, language: .japanese)
    #expect(network.lastPathComponent.hasSuffix("-DNS-10.64.0.1-Language-ja"))
    #expect(try Data(contentsOf: network.appending(path: "firmware.bin")) == japaneseFirmware)
    #expect(try Data(contentsOf: network.appending(path: wifiPath)) == japaneseWiFi)
    let seat = try profile.workingDirectory(in: folder.appending(path: "Player 2/System"), language: .japanese)
    #expect(try Data(contentsOf: seat.appending(path: "firmware.bin")) == original)
    #expect(!files.fileExists(atPath: seat.appending(path: wifiPath).path))
    #expect(try Data(contentsOf: ordinary.appending(path: "firmware.bin")) == defaultFirmware)
    #expect(try Data(contentsOf: source) == original)
}

private func dsNetworkTestFolder() throws -> URL {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "DSNetworkTest-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func dsNetworkTestFirmware(_ marker: UInt8) -> Data {
    var image = Data(repeating: 0, count: 128 * 1024)
    image.replaceSubrange(8..<12, with: "MAC0".utf8)
    image.replaceSubrange(0x1d..<0x22, with: [0x20, 0xff, 0xff, 0xc0, 0x3f])
    image[100] = marker
    return image
}

import Foundation
import Testing
@testable import HandheldStudio

struct PocketWalkerImagesTests {
    @Test
    func accessoryImportPreservesSourcesAndRejectsReplacingPairedProgress() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "walker-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }

        let firmware = directory.appending(path: "Device Firmware.bin")
        let eeprom = directory.appending(path: "Device EEPROM.bin")
        let firmwareData = Data(repeating: 0x6a, count: 48 * 1024)
        let sourceData = Data(repeating: 0xff, count: 64 * 1024)
        try firmwareData.write(to: firmware)
        try sourceData.dropLast().write(to: eeprom)

        let images = PocketWalkerImages(directory: directory.appending(path: "Paired Accessory", directoryHint: .isDirectory))
        #expect(throws: StudioError.self) { try images.install(firmware: firmware, eeprom: eeprom) }
        #expect(!files.fileExists(atPath: images.directory.path))

        try sourceData.write(to: eeprom)
        try images.install(firmware: firmware, eeprom: eeprom)
        #expect(images.installed)
        #expect(try Data(contentsOf: images.firmware) == firmwareData)
        #expect(try Data(contentsOf: images.eeprom) == sourceData)

        var pairedData = sourceData
        pairedData[7] = 0x25
        try pairedData.write(to: images.eeprom, options: .atomic)
        #expect(throws: StudioError.self) { try images.install(firmware: firmware, eeprom: eeprom) }
        #expect(try Data(contentsOf: images.eeprom) == pairedData)
        #expect(try Data(contentsOf: eeprom) == sourceData)
        #expect(try Data(contentsOf: firmware) == firmwareData)
    }
}

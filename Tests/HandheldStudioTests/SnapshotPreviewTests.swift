import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HandheldStudio
@testable import StudioCoreSupport

struct SnapshotPreviewTests {
    @Test
    func preservesNativeRasterPixelsInPNG() throws {
        let picture = try samplePicture()
        let png = try #require(SnapshotPreview.encode(picture))
        let restored = try #require(SnapshotPreview.decode(png, maximumWidth: picture.width, maximumHeight: picture.height))
        #expect(restored.width == picture.width)
        #expect(restored.height == picture.height)
        #expect(try pixels(restored) == pixels(picture))
    }

    @Test
    func strictDecodeChecksFormatAndDimensionsBeforeRestoringPixels() throws {
        let picture = try samplePicture()
        let png = try #require(SnapshotPreview.encode(picture))
        #expect(SnapshotPreview.decode(png, maximumWidth: picture.width - 1, maximumHeight: picture.height) == nil)
        #expect(SnapshotPreview.decode(png, maximumWidth: picture.width, maximumHeight: picture.height - 1) == nil)
        #expect(SnapshotPreview.decode(Data([0, 1, 2]), maximumWidth: picture.width, maximumHeight: picture.height) == nil)
        #expect(SnapshotPreview.decode(Data(png.dropLast()), maximumWidth: picture.width, maximumHeight: picture.height) == nil)

        let tiff = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(tiff, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture, nil)
        try #require(CGImageDestinationFinalize(destination))
        #expect(SnapshotPreview.decode(tiff as Data, maximumWidth: picture.width, maximumHeight: picture.height) == nil)
        let restored = try #require(SnapshotPreview.decode(tiff as Data))
        #expect(try pixels(restored) == pixels(picture))
    }

    @Test
    func boundedSnapshotReaderRejectsSparseAndNonRegularFiles() throws {
        let directory = try makeSnapshotFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = directory.appending(path: "Snapshot")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: location)
        #expect(try SnapshotFile.read(location, maximumBytes: 4) == bytes)
        #expect(throws: SnapshotFile.Issue.invalidFile) { try SnapshotFile.read(location, maximumBytes: 3) }
        #expect(throws: SnapshotFile.Issue.invalidFile) { try SnapshotFile.read(directory, maximumBytes: 4096) }
        try makeSparseSnapshot(at: location)
        #expect(throws: SnapshotFile.Issue.invalidFile) { try SnapshotFile.read(location, maximumBytes: 4096) }
        #expect(SnapshotFile.isValidStateByteCount(CoreSessionData.maximumBytes))
        #expect(!SnapshotFile.isValidStateByteCount(CoreSessionData.maximumBytes + 1))
        #expect(!SnapshotFile.isValidStateByteCount(0))
    }

    @Test
    func macSnapshotsRejectInvalidStateFilesAndKeepSlotsWithBadPreviews() throws {
        let directory = try makeSnapshotFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = directory.appending(path: "Slot 1.state")
        let store = SnapshotStore(compatibility: StateCompatibility(buildID: "new", platform: .gba, stateFormat: .mgba),
                                  acceptedROMs: ["same ROM"], alternateThreeDSBackup: false)
        let state = Data([5, 8, 13])
        let normal = try samplePicture()
        let normalPNG = try #require(SnapshotPreview.encode(normal))
        let large = try #require(try pixelContext(width: 4097, height: 1).makeImage())
        let largePNG = try #require(SnapshotPreview.encode(large))

        var envelope: [String: Any] = ["coreID": "old", "romID": "same ROM", "date": 0,
                                       "coreStateFormat": CoreStateFormat.mgba.rawValue]
        envelope["bytes"] = state.base64EncodedString()
        envelope["preview"] = normalPNG.base64EncodedString()
        try JSONSerialization.data(withJSONObject: envelope).write(to: location)
        let displayed = try #require(try store.prepareLoad(from: location).picture)
        #expect(try pixels(displayed) == pixels(normal))

        for badPreview: Any in [["corrupt": true], largePNG.base64EncodedString()] {
            envelope["preview"] = badPreview
            try JSONSerialization.data(withJSONObject: envelope).write(to: location)
            let loaded = try store.prepareLoad(from: location)
            #expect(loaded.bytes == state && loaded.picture == nil)
            let slot = try #require(store.preview(of: 1, at: location))
            #expect(slot.picture == nil)
        }

        envelope["bytes"] = ""
        try JSONSerialization.data(withJSONObject: envelope).write(to: location)
        #expect(throws: SnapshotStore.Failure.malformed) { try store.prepareLoad(from: location) }
        try makeSparseSnapshot(at: location)
        #expect(throws: SnapshotStore.Failure.malformed) { try store.prepareLoad(from: location) }
        #expect(store.preview(of: 1, at: location) == nil)
    }

    @Test
    func iPadQuickSavesKeepLegacyStateWhenAnOptionalPreviewCannotBeRead() throws {
        let directory = try makeSnapshotFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = directory.appending(path: "Quick Save.plist")
        let store = SoftwareQuickSaveStore(url: location)
        let state = Data([3, 5, 8])
        let id = "rom/core/system"
        let legacy: [String: Any] = ["data": state, "configurationID": id, "preview": "corrupt preview"]
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0).write(to: location)
        let loaded = try store.read(configurationID: id)
        #expect(loaded.state == state && loaded.preview == nil)
        do {
            _ = try store.read(configurationID: "different configuration")
            Issue.record("An incompatible quick save was accepted.")
        } catch SoftwareEmulationError.incompatibleState {}

        let large = try #require(try pixelContext(width: 513, height: 1).makeImage())
        let largePNG = try #require(SnapshotPreview.encode(large))
        try store.write(state, preview: largePNG, configurationID: id)
        let oversizedPreview = try store.read(configurationID: id)
        #expect(oversizedPreview.state == state)
        #expect(oversizedPreview.preview.flatMap(SoftwareQuickSaveStore.decodePreview) == nil)

        try store.write(Data(), preview: nil, configurationID: id)
        do {
            _ = try store.read(configurationID: id)
            Issue.record("An empty quick-save state was accepted.")
        } catch SoftwareEmulationError.invalidState {}
        try makeSparseSnapshot(at: location)
        do {
            _ = try store.read(configurationID: id)
            Issue.record("An oversized quick-save file was accepted.")
        } catch SoftwareEmulationError.invalidState {}
    }

    @Test
    func iPadQuickSavesMigrateOnlyWithinTheVerifiedROMFirmwareAndTarget() throws {
        let directory = try makeSnapshotFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let location = directory.appending(path: "Quick Save.plist")
        let store = SoftwareQuickSaveStore(url: location)
        let state = Data([3, 5, 8])
        let oldSimulator = "3310c999d0088ad05fc0c4a25ce5538fdd78cb3ab21ddb136eb6325c582ef853"
        let oldDevice = "2f5b110580617b0236c80e8bfcaec7ed915e2bb48ddc1884cd3a5bcc8655fd6a"
        let current = String(repeating: "a", count: 64)
        let later = String(repeating: "b", count: 64)
        let format = "mgba-0756cfb-ipad/v1"
        let simulator = try #require(try IPadCoreStateCompatibility.verified(platform: .gba, target: .simulator,
                                                                        buildID: current, format: format, capabilities: 7))
        let device = try #require(try IPadCoreStateCompatibility.verified(platform: .gba, target: .device,
                                                                     buildID: current, format: format, capabilities: 7))

        let legacyID = "rom/\(oldSimulator)/system"
        let currentID = "rom/\(current)/system"
        try store.write(state, preview: nil, configurationID: legacyID)
        #expect(try store.read(configurationID: currentID, compatibility: simulator).state == state)
        for rejected in ["another-rom/\(current)/system", "rom/\(current)/another-system"] {
            #expect(throws: SoftwareEmulationError.self) { try store.read(configurationID: rejected, compatibility: simulator) }
        }
        #expect(throws: SoftwareEmulationError.self) { try store.read(configurationID: currentID, compatibility: device) }
        #expect(throws: SoftwareEmulationError.self) { try store.read(configurationID: currentID) }

        try store.write(state, preview: nil, configurationID: "rom/\(oldDevice)/system")
        #expect(try store.read(configurationID: currentID, compatibility: device).state == state)
        #expect(throws: SoftwareEmulationError.self) { try store.read(configurationID: currentID, compatibility: simulator) }

        try store.write(state, preview: nil, configurationID: currentID, compatibility: simulator)
        let saved = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: location), format: nil) as? [String: Any])
        #expect(saved["configurationID"] as? String == currentID)
        #expect(saved["coreStateContract"] as? String == "iphonesimulator/\(format)")
        let laterID = "rom/\(later)/system"
        #expect(try store.read(configurationID: laterID, compatibility: simulator).state == state)
        #expect(throws: SoftwareEmulationError.self) { try store.read(configurationID: laterID, compatibility: device) }
        #expect(throws: SoftwareEmulationError.self) { try store.read(configurationID: laterID) }
    }

    @Test
    func iPadCoreStateCompatibilityRequiresTheLoadedManifestAndExactCapabilities() throws {
        let buildID = String(repeating: "0", count: 64)
        let dsFormat = "melonds-16f127d-ipad/v1"
        let dsCore = try #require(try IPadCoreStateCompatibility.verified(platform: .nds, target: .simulator,
                                                                     buildID: buildID, format: dsFormat, capabilities: 0x48))
        #expect(dsCore.identifier == "iphonesimulator/\(dsFormat)")
        #expect(try IPadCoreStateCompatibility.verified(platform: .nds, target: .simulator, buildID: buildID,
                                                        format: nil, capabilities: 0x48) == nil)
        for invalidCapabilities in [nil, 0x40, 0xd8, 0x148] as [UInt64?] {
            #expect(throws: SoftwareEmulationError.self) {
                try IPadCoreStateCompatibility.verified(platform: .nds, target: .simulator, buildID: buildID,
                                                        format: dsFormat, capabilities: invalidCapabilities)
            }
        }
        #expect(throws: SoftwareEmulationError.self) {
            try IPadCoreStateCompatibility.verified(platform: .nds, target: .simulator, buildID: "unknown",
                                                    format: dsFormat, capabilities: 0x48)
        }
        #expect(throws: SoftwareEmulationError.self) {
            try IPadCoreStateCompatibility.verified(platform: .nds, target: .simulator, buildID: buildID,
                                                    format: "melonds-16f127d/v1", capabilities: 0x48)
        }
    }

    private func makeSnapshotFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "HandheldSnapshot-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func makeSparseSnapshot(at location: URL) throws {
        try Data().write(to: location, options: .atomic)
        let file = try FileHandle(forWritingTo: location)
        defer { try? file.close() }
        try file.truncate(atOffset: 512 * 1024 * 1024)
    }

    private func samplePicture() throws -> CGImage {
        let context = try pixelContext(width: 3, height: 2)
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        context.setFillColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 1, y: 1, width: 2, height: 1))
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CGImage) throws -> Data {
        let context = try pixelContext(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * image.height)
    }

    private func pixelContext(width: Int, height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
}

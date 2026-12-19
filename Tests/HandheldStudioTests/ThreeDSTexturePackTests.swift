import Foundation
import Testing
@testable import HandheldStudio

struct ThreeDSTexturePackTests {
    @Test func installsNestedLegacyFilesInTheCorrectProfileAndKeepsSaves() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = try fixture.folder("Download/load/textures/000400000F57A100/nested")
        let readme = source.appending(path: "readme.txt")
        try Data("Instructions".utf8).write(to: readme)
        try fixture.png.write(to: source.appending(path: fixture.legacyFilename))
        #expect(fixture.pack.installedDirectory == nil)
        #expect(!fixture.pack.isUsable())

        try fixture.pack.install(from: fixture.root.appending(path: "Download"))
        #expect(fixture.pack.titleID == "000400000F57A100")
        #expect(fixture.pack.installedDirectory?.path == fixture.destination.path)
        #expect(fixture.pack.isUsable())
        #expect(try Data(contentsOf: fixture.destination.appending(path: "nested/\(fixture.legacyFilename)")) == fixture.png)
        #expect(!fixture.manager.fileExists(atPath: fixture.destination.appending(path: "nested/readme.txt").path))

        let save = fixture.gameDirectory.appending(path: "save-probe.bin")
        try fixture.png.write(to: save)
        let replacement = try fixture.folder("Replacement")
        try fixture.png.write(to: replacement.appending(path: fixture.legacyFilename))
        try fixture.pack.install(from: replacement)
        #expect(fixture.pack.isUsable())
        #expect(!fixture.manager.fileExists(atPath: fixture.destination.appending(path: "nested").path))
        #expect(try Data(contentsOf: fixture.destination.appending(path: fixture.legacyFilename)) == fixture.png)
        try fixture.pack.remove()
        #expect(fixture.pack.installedDirectory == nil)
        #expect(try Data(contentsOf: save) == fixture.png)
    }

    @Test func installsStandardMappedPackAndChecksConfigAgainBeforeUse() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = try fixture.folder("Mapped")
        try fixture.png.write(to: source.appending(path: "checker.png"))
        try fixture.dds.write(to: source.appending(path: "color.dds"))
        try fixture.ktx.write(to: source.appending(path: "pattern.ktx"))
        let configuration = Data("""
        /* Azahar preserves comments and arbitrary metadata. */
        {
            "options": { "skip_mipmap": false, "flip_png_files": true, "use_new_hash": true },
            // Each hash may refer to an image or a list of images.
            "textures": { "0xAF": "checker.png", "B0": ["color.dds"], "C0": ["pattern.ktx"] },
            "description": "https://example.com"
        }
        """.utf8)
        let installedConfig = fixture.destination.appending(path: "pack.json")
        try configuration.write(to: source.appending(path: "pack.json"))
        try fixture.pack.install(from: source)
        #expect(try Data(contentsOf: installedConfig) == configuration)
        #expect(try Data(contentsOf: fixture.destination.appending(path: "pattern.ktx")) == fixture.ktx)
        #expect(fixture.pack.isUsable())

        for json in [
            #"{"options": {"skip_mipmap": 1, "flip_png_files": true, "use_new_hash": true}}"#,
            #"{"options": {"skip_mipmap": false, "flip_png_files": true, "use_new_hash": true},}"#,
            #"{"options": {"skip_mipmap": false, "flip_png_files": true, "use_new_hash": true}, "textures":{"10000000000000000": "checker.png"}}"#
        ] {
            try Data(json.utf8).write(to: source.appending(path: "pack.json"))
            #expect(throws: ThreeDSTexturePack.Issue.invalidConfig) { try fixture.pack.install(from: source) }
            #expect(try Data(contentsOf: installedConfig) == configuration)
            try Data(json.utf8).write(to: installedConfig)
            #expect(!fixture.pack.isUsable())
            try configuration.write(to: installedConfig)
        }
    }

    @Test func rejectsBrokenImagesAndPreservesInstalledPack() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let good = try fixture.folder("Good")
        try fixture.png.write(to: good.appending(path: fixture.legacyFilename))
        try fixture.pack.install(from: good)

        let bad = try fixture.folder("Bad")
        let activeImage = fixture.destination.appending(path: fixture.legacyFilename)
        let inputImage = bad.appending(path: fixture.legacyFilename)
        let issue: any Error = ThreeDSTexturePack.Issue.invalidImage(fixture.legacyFilename)
        #expect(RuntimeAlerts.message(for: issue).contains(fixture.legacyFilename))
        for contents in [Data("not a real PNG".utf8), Data(fixture.png.dropLast(12))] {
            try contents.write(to: inputImage)
            #expect(throws: ThreeDSTexturePack.Issue.invalidImage(fixture.legacyFilename)) { try fixture.pack.install(from: bad) }
            #expect(try Data(contentsOf: activeImage) == fixture.png)
            #expect(fixture.pack.isUsable())
        }

        try Data("not a real PNG".utf8).write(to: activeImage)
        #expect(!fixture.pack.isUsable())
        #expect(fixture.pack.installedDirectory?.path == fixture.destination.path)
    }

    @Test func refusesLinkedSourceAndLinkedDestination() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = try fixture.folder("Source")
        let outside = try fixture.folder("Outside")
        let image = outside.appending(path: fixture.legacyFilename)
        try fixture.png.write(to: image)
        let link = source.appending(path: fixture.legacyFilename)

        try fixture.manager.createSymbolicLink(at: link, withDestinationURL: image)
        #expect(throws: ThreeDSTexturePack.Issue.unsafePath) { try fixture.pack.install(from: source) }
        try fixture.manager.removeItem(at: link)
        try fixture.png.write(to: link)
        try fixture.manager.createDirectory(at: fixture.destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fixture.manager.createSymbolicLink(at: fixture.destination, withDestinationURL: outside)
        #expect(throws: ThreeDSTexturePack.Issue.unsafePath) { try fixture.pack.install(from: source) }
        #expect(throws: ThreeDSTexturePack.Issue.unsafePath) { try fixture.pack.remove() }
        #expect(fixture.pack.installedDirectory == nil)
        #expect(!fixture.pack.isUsable())
        #expect(try Data(contentsOf: image) == fixture.png)
    }

    @Test func profileInUseCannotChangeItsPack() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = try fixture.folder("Source")
        try fixture.png.write(to: source.appending(path: fixture.legacyFilename))
        try fixture.pack.install(from: source)
        let lock = try SaveProfileAccess(fixture.gameDirectory)
        withExtendedLifetime(lock) {
            #expect(throws: StudioError.self) { try fixture.pack.install(from: source) }
            #expect(throws: StudioError.self) { try fixture.pack.remove() }
            #expect(fixture.pack.isUsable())
        }
    }

    private struct Fixture {
        let manager = FileManager.default
        let root: URL
        let gameDirectory: URL
        let pack: ThreeDSTexturePack
        let legacyFilename = "tex1_4x4_0123456789ABCDEF_0_mip0.png"
        var destination: URL { gameDirectory.appending(path: "Azahar/load/textures/000400000F57A100") }
        var png: Data {
            Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==")!
        }

        var dds: Data {
            var bytes = Data(repeating: 0, count: 136)
            bytes.replaceSubrange(0..<4, with: "DDS ".utf8)
            bytes.replaceSubrange(84..<88, with: "DXT1".utf8)
            bytes[4] = 124
            bytes[8] = 7
            bytes[10] = 8
            bytes[12] = 4
            bytes[16] = 4
            bytes[20] = 8
            bytes[76] = 32
            bytes[80] = 4
            bytes[109] = 16
            return bytes
        }

        var ktx: Data {
            var bytes = Data([171, 75, 84, 88, 32, 49, 49, 187, 13, 10, 26, 10])
            let fields: [UInt32] = [0x04030201, 0x1401, 1, 0x1908, 0x8058, 0x1908, 2, 2, 0, 0, 1, 1, 0, 16]
            for field in fields {
                var word = field.littleEndian
                withUnsafeBytes(of: &word) { bytes.append(contentsOf: $0) }
            }
            bytes.append(Data(repeating: 0xFF, count: 16))
            return bytes
        }

        init() throws {
            root = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "TexturePack-\(UUID())")
            try manager.createDirectory(at: root, withIntermediateDirectories: false)
            let cartridge = root.appending(path: "Probe.cxi")
            var header = Data(repeating: 0, count: 0x200)
            header.replaceSubrange(0x100..<0x104, with: "NCCH".utf8)
            header.replaceSubrange(0x118..<0x120, with: [0, 0xA1, 0x57, 0x0F, 0, 0, 4, 0])
            try header.write(to: cartridge)
            let game = Game(id: UUID(), url: cartridge, platform: .threeDS)
            let paths = StudioPaths(data: root.appending(path: "Studio"))
            gameDirectory = paths.gameDirectory(game)
            pack = try #require(ThreeDSTexturePack(for: game, paths: paths))
        }

        func folder(_ name: String) throws -> URL {
            let path = root.appending(path: name, directoryHint: .isDirectory)
            try manager.createDirectory(at: path, withIntermediateDirectories: true)
            return path
        }

        func cleanUp() { try? manager.removeItem(at: root) }
    }
}

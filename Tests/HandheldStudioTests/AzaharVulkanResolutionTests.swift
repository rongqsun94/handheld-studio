import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

@Test @MainActor
func minesweeperUsesVulkanByDefaultAndKeepsAnExplicitRenderChoice() throws {
    let fixture = try AzaharResolutionFixture(titleID: 0x000400000032E500)
    defer { fixture.remove() }
    let unrelated = try AzaharResolutionFixture()
    defer { unrelated.remove() }
    let paths = StudioPaths(data: fixture.root.appending(path: "Library"))
    let library = Library(paths: paths)
    let game = try #require(try library.insert([fixture.game]))
    let other = try #require(try library.insert([unrelated.game]))

    #expect(game.preferredThreeDSResolution == nil)
    #expect(game.threeDSResolution == .double)
    #expect(other.threeDSResolution == .native)

    try library.setThreeDSResolution(.native, for: game)
    let reopened = Library(paths: paths)
    let original = try #require(reopened.games.first { $0.id == game.id })
    #expect(original.preferredThreeDSResolution == AzaharVulkanResolution.native.rawValue)
    #expect(original.threeDSResolution == .native)
    try reopened.setThreeDSResolution(.triple, for: original)
    let supersampled = try #require(Library(paths: paths).games.first { $0.id == game.id })
    #expect(supersampled.threeDSResolution == .triple)
}

@Test func azaharVulkanResolutionEditsOnlyItsTitleAndRendererKeys() throws {
    let fixture = try AzaharResolutionFixture()
    defer { fixture.remove() }
    try FileManager.default.createDirectory(at: fixture.custom, withIntermediateDirectories: true)
    let eol = "\r\n"
    let source = "\u{FEFF}" + [
        "; retain original comments",
        "[Renderer]",
        "graphics_api=0 ; previous setting",
        "resolution_factor\\default=true",
        "texture_filter=2",
        "[Utility]",
        "graphics_api=7",
        "profile=\"other value\"",
        "[%52enderer]",
        "graphics_api=1",
        "resolution_factor\\use_global=true",
        "[Renderer\\resolution_factor]",
        "default=true",
        ""
    ].joined(separator: eol)
    try Data(source.utf8).write(to: fixture.ini)
    let unrelatedTitle = fixture.custom.appending(path: "000400000F57A200.ini")
    try Data("untouched".utf8).write(to: unrelatedTitle)

    #expect(AzaharVulkanResolution.isAvailable(for: fixture.game))
    try AzaharVulkanResolution.apply(.triple, for: fixture.game, configurationDirectory: fixture.configuration)
    let result = try Data(contentsOf: fixture.ini)
    let text = String(decoding: result, as: UTF8.self)
    #expect(text.hasPrefix("\u{FEFF}; retain original comments" + eol))
    #expect(text.contains("graphics_api=2 ; previous setting" + eol))
    #expect(text.contains("graphics_api\\default=false"))
    #expect(text.contains("graphics_api\\use_global=false"))
    #expect(text.contains("resolution_factor=3"))
    #expect(text.contains("resolution_factor\\default=false"))
    #expect(text.contains("texture_filter=2"))
    #expect(text.contains("[Utility]" + eol + "graphics_api=7" + eol + "profile=\"other value\""))
    #expect(text.contains("[%52enderer]" + eol + "graphics_api=2" + eol + "resolution_factor\\use_global=false"))
    #expect(text.contains("[Renderer\\resolution_factor]" + eol + "default=false"))
    #expect(text.components(separatedBy: "graphics_api=2").count == 3)
    #expect(try Data(contentsOf: unrelatedTitle) == Data("untouched".utf8))

    try AzaharVulkanResolution.apply(.triple, for: fixture.game, configurationDirectory: fixture.configuration)
    #expect(try Data(contentsOf: fixture.ini) == result)
    try AzaharVulkanResolution.apply(.native, for: fixture.game, configurationDirectory: fixture.configuration)
    #expect(try String(contentsOf: fixture.ini, encoding: .utf8).contains("resolution_factor=1"))
}

@Test func azaharVulkanResolutionCreatesNewQtSettingsAndRejectsUnidentifiedInputs() throws {
    let fixture = try AzaharResolutionFixture()
    defer { fixture.remove() }
    let homebrew = fixture.root.appending(path: "test.3dsx")
    let installer = fixture.root.appending(path: "test.cia")
    for rejected in [homebrew, installer] {
        try FileManager.default.copyItem(at: fixture.game, to: rejected)
        #expect(!AzaharVulkanResolution.isAvailable(for: rejected))
        #expect(throws: AzaharVulkanResolution.Issue.titleIDRequired) {
            try AzaharVulkanResolution.apply(.double, for: rejected, configurationDirectory: fixture.configuration)
        }
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.configuration.path))
    try AzaharVulkanResolution.apply(.quadruple, for: fixture.game, configurationDirectory: fixture.configuration)
    #expect(try String(contentsOf: fixture.ini, encoding: .utf8) == """
    [Renderer]
    graphics_api=2
    graphics_api\\default=false
    graphics_api\\use_global=false
    resolution_factor=4
    resolution_factor\\default=false
    resolution_factor\\use_global=false

    """)
}

@Test func azaharVulkanResolutionRejectsLinkedAndUnreadableSettings() throws {
    let fixture = try AzaharResolutionFixture()
    defer { fixture.remove() }
    let files = FileManager.default
    let other = fixture.root.appending(path: "Another Profile")
    try files.createDirectory(at: other, withIntermediateDirectories: true)
    try files.createSymbolicLink(at: fixture.configuration, withDestinationURL: other)
    #expect(throws: AzaharVulkanResolution.Issue.invalidConfiguration) {
        try AzaharVulkanResolution.apply(.double, for: fixture.game, configurationDirectory: fixture.configuration)
    }
    #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty)

    try files.removeItem(at: fixture.configuration)
    try files.createDirectory(at: fixture.configuration, withIntermediateDirectories: false)
    try files.createSymbolicLink(at: fixture.custom, withDestinationURL: other)
    #expect(throws: AzaharVulkanResolution.Issue.invalidConfiguration) {
        try AzaharVulkanResolution.apply(.double, for: fixture.game, configurationDirectory: fixture.configuration)
    }

    try files.removeItem(at: fixture.custom)
    try files.createDirectory(at: fixture.custom, withIntermediateDirectories: false)
    let otherINI = other.appending(path: "real.ini")
    let invalid = Data([0xFF, 0xFE])
    try invalid.write(to: otherINI)
    try files.createSymbolicLink(at: fixture.ini, withDestinationURL: otherINI)
    #expect(throws: AzaharVulkanResolution.Issue.invalidConfiguration) {
        try AzaharVulkanResolution.apply(.double, for: fixture.game, configurationDirectory: fixture.configuration)
    }
    #expect(try Data(contentsOf: otherINI) == invalid)
    try files.removeItem(at: fixture.ini)
    try invalid.write(to: fixture.ini)
    #expect(throws: AzaharVulkanResolution.Issue.invalidConfiguration) {
        try AzaharVulkanResolution.apply(.double, for: fixture.game, configurationDirectory: fixture.configuration)
    }
    #expect(try Data(contentsOf: fixture.ini) == invalid)
}

private struct AzaharResolutionFixture {
    let root: URL
    var game: URL { root.appending(path: "Probe.cxi") }
    var configuration: URL { root.appending(path: "config", directoryHint: .isDirectory) }
    var custom: URL { configuration.appending(path: "custom", directoryHint: .isDirectory) }
    var ini: URL { custom.appending(path: "000400000F57A100.ini") }

    init(titleID: UInt64 = 0x000400000F57A100) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "AzaharResolution-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        var header = Data(repeating: 0, count: 0x200)
        header.replaceSubrange(0x100..<0x104, with: "NCCH".utf8)
        withUnsafeBytes(of: titleID.littleEndian) { bytes in
            header.replaceSubrange(0x118..<0x120, with: bytes)
        }
        try header.write(to: game)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

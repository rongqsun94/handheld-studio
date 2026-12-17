import Foundation
import Testing
@testable import ModernPlatforms

@Test
func edenGraphicsUsesTheNROFileNameAndRetainsOtherPerGameSettings() throws {
    let configuration = FileManager.default.temporaryDirectory.appending(path: "EdenGraphics-\(UUID())")
    defer { try? FileManager.default.removeItem(at: configuration) }
    let custom = configuration.appending(path: "custom", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
    let game = configuration.appending(path: "Color Grid.nro")
    let native = #"""
    [Renderer]
    scaling_filter=3
    resolution_setup=1
    resolution_setup\use_global=true
    [Controls]
    motion_enabled=true
    """#
    try nro(ownerID: 0).write(to: game)
    let global = configuration.appending(path: "qt-config.ini")
    let other = custom.appending(path: "Other.nro.ini")
    let target = custom.appending(path: "Color Grid.nro.ini")
    for file in [global, other, target] { try native.write(to: file, atomically: true, encoding: .utf8) }

    for (scale, value) in [(SwitchRenderScale.native, 3), (.double, 6), (.triple, 7), (.quadruple, 8)] {
        try EdenGameGraphics.apply(scale, for: game, titleID: nil,
                                   keys: configuration.appending(path: "prod.keys"), configuration: configuration)
        let result = try String(contentsOf: target, encoding: .utf8)
        #expect(result.contains("resolution_setup=\(value)"))
        #expect(result.contains(#"resolution_setup\use_global=false"#))
        #expect(result.contains(#"resolution_setup\default=false"#))
        #expect(result.components(separatedBy: "resolution_setup=").count == 2)
        #expect(result.contains("scaling_filter=3"))
        #expect(result.contains("[Controls]\nmotion_enabled=true"))
    }
    #expect(try String(contentsOf: global, encoding: .utf8) == native)
    #expect(try String(contentsOf: other, encoding: .utf8) == native)
}

@Test
func edenGraphicsUsesTheEdenProgramIDForTitlesAndFallsBackForUntitledPrograms() throws {
    let configuration = FileManager.default.temporaryDirectory.appending(path: "EdenGraphics-\(UUID())")
    defer { try? FileManager.default.removeItem(at: configuration) }
    try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
    let numberedNRO = configuration.appending(path: "Numbered.nro")
    let untitledNRO = configuration.appending(path: "Untitled.nro")
    let profileTitleID: UInt64 = 0x0100ABC012340000
    let selectedTitleID: UInt64 = 0x0100BEE012340000
    let keys = configuration.appending(path: "prod.keys")
    let global = configuration.appending(path: "qt-config.ini")
    try nro(ownerID: profileTitleID).write(to: numberedNRO)
    try Data("NRO without NACP".utf8).write(to: untitledNRO)
    try "[Controls]\nmotion_enabled=true\n".write(to: global, atomically: true, encoding: .utf8)

    try EdenGameGraphics.apply(.double, for: numberedNRO, titleID: selectedTitleID,
                               keys: keys, configuration: configuration)
    let numbered = try String(contentsOf: configuration.appending(path: "custom/0100ABC012340000.ini"),
                              encoding: .utf8)
    #expect(numbered.contains("resolution_setup=6"))

    try EdenGameGraphics.apply(.triple, for: configuration.appending(path: "Title.nsp"), titleID: selectedTitleID,
                               keys: keys, configuration: configuration)
    let selected = try String(contentsOf: configuration.appending(path: "custom/0100BEE012340000.ini"),
                              encoding: .utf8)
    #expect(selected.contains("resolution_setup=7"))

    let namedFile = configuration.appending(path: "custom/Untitled.nro.ini")
    let unrelatedFile = configuration.appending(path: "custom/Other.nro.ini")
    let oldSetting = #"""
    [Renderer]
    resolution_setup=3
    resolution_setup\use_global=false
    """#
    for file in [namedFile, unrelatedFile] { try oldSetting.write(to: file, atomically: true, encoding: .utf8) }
    try EdenGameGraphics.apply(.quadruple, for: untitledNRO, titleID: nil, keys: keys, configuration: configuration)
    let globalResult = try String(contentsOf: global, encoding: .utf8)
    #expect(globalResult.contains("resolution_setup=8"))
    #expect(!globalResult.contains(#"resolution_setup\use_global"#))
    #expect(globalResult.contains("[Controls]\nmotion_enabled=true"))
    #expect(try String(contentsOf: namedFile, encoding: .utf8).contains("resolution_setup=8"))
    #expect(try String(contentsOf: configuration.appending(path: "custom/0100ABC012340000.ini"),
                       encoding: .utf8).contains("resolution_setup=8"))
    #expect(try String(contentsOf: unrelatedFile, encoding: .utf8) == oldSetting)
}

private func nro(ownerID: UInt64) -> Data {
    let assetHeader = 0x80
    let controlAsset = 0x38
    let controlSize = 0x4000
    var bytes = Data(repeating: 0, count: assetHeader + controlAsset + controlSize)
    func place<T: FixedWidthInteger>(_ value: T, at offset: Int) {
        var field = value.littleEndian
        withUnsafeBytes(of: &field) { bytes.replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }
    bytes.replaceSubrange(0x10..<0x14, with: "NRO0".utf8)
    place(UInt32(assetHeader), at: 0x18)
    bytes.replaceSubrange(assetHeader..<assetHeader + 4, with: "ASET".utf8)
    place(UInt64(controlAsset), at: assetHeader + 0x18)
    place(UInt64(controlSize), at: assetHeader + 0x20)
    place(ownerID, at: assetHeader + controlAsset + 0x3078)
    return bytes
}

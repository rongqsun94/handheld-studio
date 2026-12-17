import Foundation
import Testing
@testable import ModernPlatforms

@Test
func routesStandaloneSwitchPackagesWithoutChangingEncryptedArchiveLaunch() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SwitchPackageTest-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    func number(_ value: Int, bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
    func package(_ entries: [(String, String)]) -> Data {
        var index = Data()
        var names = Data()
        var payload = Data()
        for (name, contents) in entries {
            index.append(contentsOf: number(payload.count, bytes: 8))
            index.append(contentsOf: number(contents.utf8.count, bytes: 8))
            index.append(contentsOf: number(names.count, bytes: 4))
            index.append(contentsOf: [0, 0, 0, 0])
            names.append(contentsOf: name.utf8)
            names.append(0)
            payload.append(contentsOf: contents.utf8)
        }
        var header = Data("PFS0".utf8)
        header.append(contentsOf: number(entries.count, bytes: 4))
        header.append(contentsOf: number(names.count, bytes: 4))
        header.append(contentsOf: [0, 0, 0, 0])
        return header + index + names + payload
    }

    let exefs = folder.appending(path: "Original.nsp")
    let packageEntries = [("main", "NSO0"), ("main.npdm", "META")]
    let original = package(packageEntries)
    try original.write(to: exefs)
    let profile = folder.appending(path: "OtherProfile")
    #expect(try ModernLauncher.launchArguments(for: exefs, engine: .ryubing, profile: profile) == [
        "--no-gui", "--use-main-config", "--profile", "RyuPlayer", "--root-data-dir", profile.path, exefs.path
    ])

    try package(packageEntries + [("archive.nca", "data")]).write(to: exefs)
    #expect(try ModernLauncher.launchArguments(for: exefs, engine: .ryubing) == [exefs.path])
    try original.dropLast().write(to: exefs)
    #expect(try ModernLauncher.launchArguments(for: exefs, engine: .ryubing) == [exefs.path])

    let nso = folder.appending(path: "Original.nso")
    try Data("NSO0".utf8).write(to: nso)
    #expect(try ModernLauncher.launchArguments(for: nso, engine: .ryubing) == ["--no-gui", "--use-main-config", nso.path])
    try Data("data".utf8).write(to: nso)
    #expect(try ModernLauncher.launchArguments(for: nso, engine: .ryubing) == [nso.path])
}

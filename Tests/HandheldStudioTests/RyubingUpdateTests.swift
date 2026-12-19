import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

@Test
func ryubingUpdateStoreUsesNativeTitlePathAndPreservesRegistration() throws {
    let files = FileManager.default
    let profile = files.temporaryDirectory.appending(path: "Ryubing Update \(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: profile, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: profile) }

    #expect(RyubingUpdateStore(profile: profile, titleID: "not a title") == nil)
    let store = try #require(RyubingUpdateStore(profile: profile, titleID: " 0100000012AB4802 "))
    #expect(store.folder.lastPathComponent == "0100000012ab4000")
    #expect(store.folder.deletingLastPathComponent().lastPathComponent == "games")
    #expect(store.document.lastPathComponent == "updates.json")
    #expect(try store.load() == SwitchUpdateChoices(selection: .base))
    #expect(!files.fileExists(atPath: store.document.path))

    let first = profile.appending(path: "Update 1.nsp")
    let second = profile.appending(path: "更新 2.xci")
    try Data([1]).write(to: first)
    try Data([2]).write(to: second)
    try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
    let native: [String: Any] = [
        "selected": first.path,
        "paths": [first.path, second.path, first.path],
        "futureMetadata": ["revision": 3, "label": "kept"] as [String: Any],
    ]
    try JSONSerialization.data(withJSONObject: native).write(to: store.document)
    let loaded = try store.load()
    #expect(loaded == SwitchUpdateChoices(selection: .package(first), packages: [first, second]))

    let switched = SwitchUpdateChoices(selection: .package(second), packages: loaded.packages)
    try store.save(switched, previous: loaded)
    #expect(try store.load() == switched)
    let cleared = SwitchUpdateChoices(selection: .base, packages: loaded.packages)
    try store.save(cleared, previous: switched)
    #expect(try store.load() == cleared)

    let data = try Data(contentsOf: store.document)
    let written = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let metadata = try #require(written["futureMetadata"] as? [String: Any])
    #expect(written["selected"] as? String == "")
    #expect(written["paths"] as? [String] == [first.path, second.path])
    #expect(written["Selected"] == nil)
    #expect(metadata["revision"] as? Int == 3)
    #expect(metadata["label"] as? String == "kept")
    #expect(try Data(contentsOf: first) == Data([1]))
    #expect(try Data(contentsOf: second) == Data([2]))
}

@Test
func ryubingUpdateStoreRejectsAnOutdatedWrite() throws {
    let files = FileManager.default
    let profile = files.temporaryDirectory.appending(path: "Ryubing Update Stale \(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: profile) }
    let store = try #require(RyubingUpdateStore(profile: profile, titleID: "0100000012AB4000"))
    let previous = try store.load()
    try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
    let external = profile.appending(path: "Native Update.nsp")
    let contents: [String: Any] = ["selected": external.path, "paths": [external.path]]
    let native = try JSONSerialization.data(withJSONObject: contents)
    try native.write(to: store.document)

    #expect(throws: RyubingUpdateStore.Issue.configurationChanged) {
        try store.save(.init(selection: .base), previous: previous)
    }
    #expect(try Data(contentsOf: store.document) == native)
    #expect(try store.load() == SwitchUpdateChoices(selection: .package(external), packages: [external]))
}

@Test
func ryubingUpdateStoreRefusesUnreadableOrUnregisteredSelections() throws {
    let files = FileManager.default
    let profile = files.temporaryDirectory.appending(path: "Ryubing Update Selection \(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: profile, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: profile) }
    let store = try #require(RyubingUpdateStore(profile: profile, titleID: "0100000012AB4000"))
    let existing = profile.appending(path: "Installed.nsp")
    let missing = profile.appending(path: "Moved.nsp")
    try Data([1]).write(to: existing)
    try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
    let contents: [String: Any] = ["selected": missing.path, "paths": [missing.path]]
    let native = try JSONSerialization.data(withJSONObject: contents)
    try native.write(to: store.document)
    let previous = try store.load()

    #expect(throws: RyubingUpdateStore.Issue.selectedPackageUnreadable) {
        try store.save(previous, previous: previous)
    }
    let unregistered = SwitchUpdateChoices(selection: .package(existing), packages: previous.packages)
    #expect(throws: RyubingUpdateStore.Issue.selectedPackageUnreadable) {
        try store.save(unregistered, previous: previous)
    }
    #expect(try Data(contentsOf: store.document) == native)

    let cleared = SwitchUpdateChoices(selection: .base, packages: previous.packages)
    try store.save(cleared, previous: previous)
    #expect(try store.load() == cleared)
}

@Test
func ryubingUpdateStoreReportsUnreadableConfigurationAndPreservesItsBytes() throws {
    let files = FileManager.default
    let profile = files.temporaryDirectory.appending(path: "Ryubing Update Invalid \(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: profile) }
    let store = try #require(RyubingUpdateStore(profile: profile, titleID: "0100000012AB4000"))
    try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
    let invalid = Data("unreadable configuration".utf8)
    try invalid.write(to: store.document)

    #expect(throws: RyubingUpdateStore.Issue.configurationUnreadable) { try store.load() }
    let issue: any Error = RyubingUpdateStore.Issue.configurationUnreadable
    #expect(RuntimeAlerts.message(for: issue) == "Ryubing 的更新配置无法读取。请在模拟器里检查这个游戏的更新设置。")
    #expect(try Data(contentsOf: store.document) == invalid)
}

@Test
func ryubingUpdateLaunchDefersOfflinePathsAndChecksTheNativeSelection() throws {
    let fixture = try SwitchIdentificationFixture()
    defer { fixture.remove() }
    let game = try fixture.package([.baseProgram, .baseMeta])
    let profileRoot = fixture.folder.appending(path: "Ryujinx", directoryHint: .isDirectory)
    let profile = try #require(SwitchSystemProfile(engine: .ryubing, application: fixture.folder.appending(path: "Ryujinx.app"),
                                                    environment: ["HANDHELD_STUDIO_RYUBING_PROFILE": profileRoot.path]))
    let store = try #require(RyubingUpdateStore(profile: profileRoot, titleID: "0100000012AB2000"))
    try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: profile.keys.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixture.keys, to: profile.keys)

    let offline = fixture.folder.appending(path: "Offline Update.nsp")
    let missingSelection = try JSONSerialization.data(withJSONObject: ["paths": [offline.path], "selected": offline.path])
    try missingSelection.write(to: store.document)
    try RyubingUpdateStore.checkSelectedUpdate(for: game, profile: profile)
    #expect(try Data(contentsOf: store.document) == missingSelection)

    let wrongPackage = try fixture.package([.addOnData])
    let legacy = try JSONSerialization.data(withJSONObject: ["paths": ["Older Relative Entry.nsp"], "selected": wrongPackage.path])
    try legacy.write(to: store.document)
    #expect(throws: SwitchUpdateValidation.Issue.addOnOnly) {
        try RyubingUpdateStore.checkSelectedUpdate(for: game, profile: profile)
    }
    #expect(try Data(contentsOf: store.document) == legacy)
}

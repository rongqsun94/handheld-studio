import Foundation
import Testing
@testable import HandheldStudio

@Test
func ryubingDLCStoreReadsGroupedNativeRowsAndPreservesMetadata() throws {
    let profile = FileManager.default.temporaryDirectory.appending(path: "Ryubing DLC \(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: profile) }
    let store = try #require(RyubingDLCStore(profile: profile, titleID: "0100000012AB4800"))
    #expect(store.titleID == 0x0100000012AB4000)
    #expect(store.folder.lastPathComponent == "0100000012ab4000")
    #expect(store.document.lastPathComponent == "dlc.json")
    #expect(try store.load().isEmpty)

    let archive = profile.appending(path: "追加 内容.nsp")
    try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: archive)
    let firstID: UInt64 = 0x0100000012AB5001
    let first: [String: Any] = [
        "path": "/first.nca", "title_id": firstID, "is_enabled": true, "source_label": "keep"
    ]
    let native: [[String: Any]] = [["path": archive.path, "dlc_nca_list": [first], "scan_revision": 9]]
    try JSONSerialization.data(withJSONObject: native).write(to: store.document)

    let stored = try store.load()
    let original = try #require(stored.first)
    #expect(original.id == SwitchDLCItem.ID(archive: archive, ncaPath: "/first.nca"))
    #expect(original.enabled)
    #expect(original.title == "0100000012AB5001")
    let second = SwitchDLCItem(archive: archive, titleID: 0x0100000012AB5002, ncaPath: "/second.nca", enabled: true)
    var disabled = original
    disabled.enabled = false
    try store.save([disabled, second], previous: stored)
    #expect(try store.load() == [disabled, second])

    let data = try Data(contentsOf: store.document)
    let saved = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    let group = try #require(saved.first)
    let rows = try #require(group["dlc_nca_list"] as? [[String: Any]])
    #expect(saved.count == 1)
    #expect(group["scan_revision"] as? Int == 9)
    #expect(rows[0]["source_label"] as? String == "keep")
    #expect(rows[0]["title_id"] as? UInt64 == firstID)
    #expect(rows[0]["is_enabled"] as? Bool == false)
    #expect(rows[1]["path"] as? String == "/second.nca")
    #expect(rows[1]["is_enabled"] as? Bool == true)

    let otherArchive = profile.appending(path: "Another Pack.nsp")
    try Data([4]).write(to: otherArchive)
    let other = SwitchDLCItem(archive: otherArchive, titleID: 0x0100000012AB5003, ncaPath: "/other.nca", enabled: true)
    try store.save([disabled, second, other], previous: [disabled, second])
    let remaining = SwitchDLCItem(archive: archive, titleID: 0x0100000012AB5004, ncaPath: "/last.nca", enabled: true)
    let expanded = [disabled, second, other, remaining]
    try store.save(expanded, previous: [disabled, second, other])
    #expect(try store.load() == expanded)

    try store.save([], previous: expanded)
    #expect(try store.load().isEmpty)
    #expect(try Data(contentsOf: archive) == Data([1, 2, 3]))
}

@Test
func ryubingDLCStoreRejectsConflictsAndKeepsMissingNativeRowsRemovable() throws {
    let profile = FileManager.default.temporaryDirectory.appending(path: "Ryubing DLC Conflict \(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: profile) }
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    let store = try #require(RyubingDLCStore(profile: profile, titleID: "0100000012AB4000"))
    let original = profile.appending(path: "Original.nsp")
    let copy = profile.appending(path: "Copy.nsp")
    try Data([1]).write(to: original)
    try Data([2]).write(to: copy)
    let first = SwitchDLCItem(archive: original, titleID: 0x0100000012AB5001, ncaPath: "/first.nca", enabled: true)
    let duplicate = SwitchDLCItem(archive: copy, titleID: first.titleID, ncaPath: "/other.nca", enabled: true)

    try store.save([first], previous: [])
    let native = try Data(contentsOf: store.document)
    #expect(throws: StudioError.self) { try store.save([first, duplicate], previous: [first]) }
    #expect(throws: StudioError.self) { try store.save([duplicate], previous: []) }
    #expect(try Data(contentsOf: store.document) == native)

    let unrelated = SwitchDLCItem(archive: copy, titleID: 0x0100000012AB7001, ncaPath: "/other.nca", enabled: true)
    #expect(throws: StudioError.self) { try store.save([first, unrelated], previous: [first]) }
    try FileManager.default.removeItem(at: original)
    var disabled = first
    disabled.enabled = false
    try store.save([disabled], previous: [first])
    #expect(throws: StudioError.self) { try store.save([first], previous: [disabled]) }
    try store.save([], previous: [disabled])
    #expect(try store.load().isEmpty)
}

@Test
func ryubingDLCStorePreservesMalformedNativeDocument() throws {
    let profile = FileManager.default.temporaryDirectory.appending(path: "Ryubing DLC Native \(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: profile) }
    let store = try #require(RyubingDLCStore(profile: profile, titleID: "0100000012AB4000"))
    try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
    let damaged = Data("[{\"path\":\"/Missing.nsp\",\"dlc_nca_list\": [{\"path\":\"/nca.nca\",\"title_id\":true,\"is_enabled\":1}]}]".utf8)
    try damaged.write(to: store.document)
    #expect(throws: StudioError.self) { try store.load() }
    #expect(throws: StudioError.self) { try store.save([], previous: []) }
    #expect(try Data(contentsOf: store.document) == damaged)
}

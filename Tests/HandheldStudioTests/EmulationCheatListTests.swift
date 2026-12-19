import Foundation
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@Suite
struct EmulationCheatListTests {
    @Test
    func preservesBothExistingJSONFormats() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cheats-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let id = UUID()
        let code = "12345678 12345678"

        func verify<Entry: Codable>(_ entry: Entry, titleKey: String) throws {
            let legacy = """
                [{"id":"\(id)","\(titleKey)":"Example","code":"\(code)","enabled":true}]
                """
            try Data(legacy.utf8).write(to: file)
            let decoded = try #require(EmulationCheatList.read(Entry.self, from: file).first)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let encoded = try encoder.encode([decoded])
            #expect(encoded == (try encoder.encode([entry])))
            let records = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
            let record = try #require(records.first)
            #expect(Set(record.keys) == ["id", titleKey, "code", "enabled"])
        }

        try verify(GameCheat(id: id, name: "Example", code: code, enabled: true), titleKey: "name")
        try verify(EmulationCheat(id: id, title: "Example", code: code, enabled: true), titleKey: "title")
    }

    @Test
    func restoresPreviousCoreStateIfApplyingOrWritingFails() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cheats-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let previous = Data("previous".utf8)
        try previous.write(to: file)
        let original = EmulationCheatList.ApplyError.rejected(enabledIndex: 1)
        var steps: [String] = []

        do {
            try EmulationCheatList.save(to: file) {
                steps.append("apply")
                throw original
            } encoded: {
                steps.append("encode")
                return Data()
            } rollback: {
                steps.append("rollback")
            }
            Issue.record("Saving succeeded after the core rejected a cheat.")
        } catch EmulationCheatList.ApplyError.rejected(let index) {
            #expect(index == 1)
        }
        #expect(steps == ["apply", "rollback"])
        #expect(try Data(contentsOf: file) == previous)

        steps.removeAll()
        try EmulationCheatList.save(to: file) {
            steps.append("apply")
        } encoded: {
            steps.append("encode")
            return Data("updated".utf8)
        } rollback: {
            steps.append("rollback")
        }
        #expect(steps == ["apply", "encode"])
        #expect(try Data(contentsOf: file) == Data("updated".utf8))

        steps.removeAll()
        // A regular file cannot be the parent directory of the new JSON file.
        let unavailable = file.appending(path: "Cheats.json")
        #expect(throws: (any Error).self) {
            try EmulationCheatList.save(to: unavailable) {
                steps.append("apply")
            } encoded: {
                steps.append("encode")
                return Data()
            } rollback: {
                steps.append("rollback")
            }
        }
        #expect(steps == ["apply", "encode", "rollback"])
    }

    @Test(arguments: [false, true])
    func keepsBothCausesWhenCompensationFails(writingFails: Bool) throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cheats-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let previous = Data("previous".utf8)
        try previous.write(to: file)
        let destination = writingFails ? file.appending(path: "Cheats.json") : file
        let primary = StudioError("The new list failed after applying one code.")
        let compensation = StudioError("The previous list was rejected.")
        var coreCodes = ["previous code"]
        do {
            try EmulationCheatList.save(to: destination) {
                coreCodes = ["new code"]
                if !writingFails { throw primary }
            } encoded: {
                Data("updated".utf8)
            } rollback: {
                coreCodes.removeAll()
                throw compensation
            }
            Issue.record("The transaction reported success after both the change and compensation failed.")
        } catch let error as EmulationCheatList.RollbackFailure {
            if writingFails {
                #expect((error.original as NSError).domain == NSCocoaErrorDomain)
            } else {
                #expect(error.original.localizedDescription == primary.localizedDescription)
            }
            #expect(error.rollback.localizedDescription == compensation.localizedDescription)
            let alert = RuntimeAlerts.message(for: error)
            #expect(alert.contains(error.original.localizedDescription))
            #expect(alert.contains(error.rollback.localizedDescription))
            #expect(alert.contains("无法恢复之前的金手指。请重新打开游戏。"))
        }
        #expect(coreCodes.isEmpty)
        #expect(try Data(contentsOf: file) == previous)
    }

}

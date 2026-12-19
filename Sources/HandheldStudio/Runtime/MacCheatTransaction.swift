import Foundation
import StudioCoreSupport

struct MacCheatTransaction: Sendable {
    enum Issue: Error, Equatable {
        case invalidList
        case invalidName
        case invalidCode(String)
        case clearFailed
        case rejected(String)
    }

    let destination: URL
    let previous: [GameCheat]

    /// Keep the native list and its file in one FIFO command so frames see only the committed list.
    func save(_ draft: [GameCheat], in core: OpaquePointer) throws -> [GameCheat]? {
        let entries = try Self.validate(draft, in: core)
        guard entries != previous else { return nil }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try EmulationCheatList.replace(entries, replacing: previous, at: destination, in: core) { error, list in
            Self.applicationIssue(error, entries: list)
        }
        return entries
    }

    static func validate(_ entries: [GameCheat], in core: OpaquePointer) throws(Issue) -> [GameCheat] {
        guard entries.count <= GameCheat.maximumEntries, Set(entries.map(\.id)).count == entries.count else {
            throw .invalidList
        }
        return try entries.map { entry throws(Issue) in
            var cleaned = entry
            cleaned.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...80).contains(cleaned.name.count) else {
                throw .invalidName
            }
            guard let code = EmulationCheatList.validatedCode(entry.code, in: core) else {
                throw .invalidCode(cleaned.name)
            }
            cleaned.code = code
            return cleaned
        }
    }

    static func apply(_ entries: [GameCheat], to core: OpaquePointer) throws(Issue) {
        do {
            try EmulationCheatList.applyEntries(entries, to: core)
        } catch {
            throw applicationIssue(error, entries: entries)
        }
    }

    private static func applicationIssue(_ error: EmulationCheatList.ApplyError, entries: [GameCheat]) -> Issue {
        switch error {
        case .clearFailed: return .clearFailed
        case .rejected(let index): return .rejected(entries.filter(\.enabled)[index].name)
        }
    }
}

import Foundation
import RetroBridge

public protocol EmulationCheatEntry: Encodable {
    var code: String { get }
    var enabled: Bool { get }
}

public enum EmulationCheatList {
    public enum ApplyError: Error, Equatable {
        case clearFailed
        case rejected(enabledIndex: Int)
    }

    public struct RollbackFailure: Error {
        public let original: any Error
        public let rollback: any Error
    }

    /// The caller supplies its existing Codable entry type and file path.
    public static func read<Entry: Decodable>(_ type: Entry.Type, from file: URL) throws -> [Entry] {
        try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
    }

    /// Call only on the session's owning thread, like the rest of the core API.
    public static func isValid(_ code: String, in session: OpaquePointer) -> Bool {
        guard !code.utf8.contains(0) else { return false }
        return code.withCString { rb_cheat_code_is_valid(session, $0) }
    }

    public static func validatedCode(_ code: String, in session: OpaquePointer) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValid(trimmed, in: session) ? trimmed : nil
    }

    /// Appending to a core uses dense indices in the order of its enabled entries.
    public static func apply(_ enabledCodes: some Sequence<String>, to session: OpaquePointer) throws(ApplyError) {
        let codes = Array(enabledCodes)
        // Reject a string C would truncate before changing the existing core list.
        if let index = codes.firstIndex(where: { $0.utf8.contains(0) }) {
            throw ApplyError.rejected(enabledIndex: index)
        }
        guard rb_clear_cheats(session) else { throw ApplyError.clearFailed }
        for (index, code) in codes.enumerated() {
            guard code.withCString({ rb_set_cheat(session, UInt32(index), true, $0) }) else {
                throw ApplyError.rejected(enabledIndex: index)
            }
        }
    }

    public static func applyEntries(_ entries: [some EmulationCheatEntry],
                                    to session: OpaquePointer) throws(ApplyError) {
        try apply(entries.lazy.filter(\.enabled).map(\.code), to: session)
    }

    /// The entry type keeps its existing file encoding. The shared transaction applies,
    /// publishes and, if needed, restores the native list on the owning core thread.
    public static func replace<Entry: EmulationCheatEntry>(
        _ entries: [Entry], replacing previous: [Entry], at file: URL, in session: OpaquePointer,
        mapError: (ApplyError, [Entry]) -> any Error = { error, _ in error }
    ) throws {
        let data = try JSONEncoder().encode(entries)
        func apply(_ list: [Entry]) throws {
            do { try applyEntries(list, to: session) }
            catch { throw mapError(error, list) }
        }
        try save(to: file) {
            try apply(entries)
        } encoded: {
            data
        } rollback: {
            try apply(previous)
        }
    }

    /// Publish the file after the core accepts the change. Restore the caller's previous
    /// list on either failure. Preserve both errors if restoration also fails.
    public static func save(to file: URL, apply: () throws -> Void, encoded: () throws -> Data,
                            rollback: () throws -> Void) throws {
        do {
            try apply()
            try encoded().write(to: file, options: .atomic)
        } catch let original {
            do { try rollback() }
            catch { throw RollbackFailure(original: original, rollback: error) }
            throw original
        }
    }
}

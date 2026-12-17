import Foundation
import ModernPlatforms
import ROMCatalog

enum SwitchTitleID {
    static func inspect(_ url: URL, keys: URL?) async -> SwitchGameIdentification {
        let worker = Task.detached(priority: .userInitiated) {
            SwitchGameIdentification.inspect(url, keys: keys)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func detect(for game: Game, profile: SwitchSystemProfile?, allowStandalone: Bool = false) async -> String? {
        let result = await inspect(game.url, keys: profile?.keys)
        guard !Task.isCancelled,
              result.status == .baseGame || (allowStandalone && result.status == .standaloneProgram) else { return nil }
        return result.titleID.flatMap(normalize)
    }

    static func normalize(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isHex(trimmed, count: 16), UInt64(trimmed, radix: 16) != 0 else { return nil }
        return trimmed.uppercased()
    }

    static func isHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }
}

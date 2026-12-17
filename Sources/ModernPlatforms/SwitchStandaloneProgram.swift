import Foundation
import ROMCatalog

public enum SwitchStandaloneProgram {
    static func usesGameWindow(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "nro": return true
        case "nsp": return SwitchContainerInspection.inspect(url)?.hasStandaloneProgram == true
        case "nso":
            guard let file = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? file.close() }
            return (try? file.read(upToCount: 4)) == Data("NSO0".utf8)
        default: return false
        }
    }

    public static func titleID(for url: URL) -> String? {
        guard url.pathExtension.lowercased() == "nsp" else { return nil }
        return SwitchContainerInspection.inspect(url)?.standaloneTitleID
    }
}

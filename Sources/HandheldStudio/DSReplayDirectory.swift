import Foundation

struct DSReplayDirectory: Sendable {
    private let folder: URL
    var system: URL { folder.appending(path: "System") }
    var saves: URL { folder.appending(path: "Saves") }

    init() throws {
        let files = FileManager.default
        folder = files.temporaryDirectory.appending(path: "handheld-replay-\(UUID().uuidString)",
                                                     directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
    }

    func populate(from system: URL, saves: URL) throws {
        let files = FileManager.default
        try copyTree(from: system, to: self.system)
        try files.createDirectory(at: self.saves, withIntermediateDirectories: false)
        let virtualCards = saves.appending(path: "melonDS DS", directoryHint: .isDirectory)
        if files.fileExists(atPath: virtualCards.path) {
            try copyTree(from: virtualCards, to: self.saves.appending(path: "melonDS DS"))
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func copyTree(from source: URL, to destination: URL) throws {
        // A core may write firmware or a virtual SD image independently of the frontend.
        let files = FileManager.default
        try files.copyItem(at: source, to: destination)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey]
        guard try destination.resourceValues(forKeys: keys).isSymbolicLink == false else {
            throw InputReplaySessionIssue.dsSymlink
        }
        for path in try files.subpathsOfDirectory(atPath: destination.path) {
            guard try destination.appending(path: path).resourceValues(forKeys: keys).isSymbolicLink == false else {
                throw InputReplaySessionIssue.dsSymlink
            }
        }
    }
}

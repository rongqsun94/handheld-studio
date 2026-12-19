import Foundation
import ModernPlatforms

struct SwitchModShelf: Sendable {
    enum Issue: Error, Equatable, Sendable {
        case invalidTitleID
        case ambiguousTitleFolder
        case invalidFolderName
        case missingContentFolders
        case sourceInsideModFolder
        case locationChanged
        case linkedContentFolder
        case duplicateContentFolder(String)
        case unreadableFolder
        case unsupportedFile
        case nameInUse(String)
        case expectedDirectory
    }

    struct Mod: Identifiable, Sendable {
        let url: URL
        let installed: Bool
        var id: URL { url }
        var name: String { url.lastPathComponent }
    }

    private var manager: FileManager { .default }
    let installedFolder: URL
    private let archive: URL
    private let disabledFolder: URL
    private let stagingFolder: URL

    init(modRoot: URL, engine: ModernEngine, titleID: String) throws {
        guard let id = SwitchTitleID.normalize(titleID) else { throw Issue.invalidTitleID }
        let modRoot = modRoot.resolvingSymlinksInPath()
        let folderName = engine == .ryubing ? id.lowercased() : id
        if engine == .ryubing {
            let matches = try Self.children(in: modRoot).filter { $0.lastPathComponent.lowercased() == folderName }
            guard matches.count < 2 else { throw Issue.ambiguousTitleFolder }
            installedFolder = matches.first ?? modRoot.appending(path: folderName, directoryHint: .isDirectory)
        } else {
            installedFolder = modRoot.appending(path: folderName, directoryHint: .isDirectory)
        }
        archive = modRoot.appending(path: ".handheld-studio", directoryHint: .isDirectory)
        disabledFolder = archive.appending(path: "disabled/\(folderName)", directoryHint: .isDirectory)
        stagingFolder = archive.appending(path: "staging", directoryHint: .isDirectory)
    }

    func mods() throws -> [Mod] {
        try validateArchive()
        let installed = try Self.children(in: installedFolder).compactMap { try mod(at: $0, installed: true) }
        let disabled = try Self.children(in: disabledFolder).compactMap { try mod(at: $0, installed: false) }
        return (installed + disabled).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func openableFolder() throws -> URL {
        try Self.prepareDirectory(installedFolder)
        return installedFolder
    }

    func install(from input: URL) throws {
        let hasAccess = input.startAccessingSecurityScopedResource()
        defer { if hasAccess { input.stopAccessingSecurityScopedResource() } }
        let name = input.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { throw Issue.invalidFolderName }
        try validateArchive()
        let roots = try layers(in: input)
        guard !roots.isEmpty else { throw Issue.missingContentFolders }
        let destination = installedFolder.appending(path: name, directoryHint: .isDirectory)
        try ensureUnused(destination)
        try ensureUnused(disabledFolder.appending(path: name, directoryHint: .isDirectory))

        try Self.prepareDirectory(stagingFolder)
        let staging = stagingFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let stagingPath = staging.resolvingSymlinksInPath().path
        for root in roots.values {
            guard !stagingPath.hasPrefix(root.resolvingSymlinksInPath().path + "/") else {
                throw Issue.sourceInsideModFolder
            }
            try verifyTree(root)
        }

        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        for (layer, source) in roots {
            try manager.copyItem(at: source, to: staging.appending(path: layer, directoryHint: .isDirectory))
        }
        try Self.prepareDirectory(installedFolder)
        try manager.moveItem(at: staging, to: destination)
    }

    func setInstalled(_ installed: Bool, for mod: Mod) throws {
        guard installed != mod.installed else { return }
        try validateArchive()
        let previousFolder = installed ? disabledFolder : installedFolder
        let newFolder = installed ? installedFolder : disabledFolder
        guard mod.url.deletingLastPathComponent().resolvingSymlinksInPath().path == previousFolder.resolvingSymlinksInPath().path,
              try self.mod(at: mod.url, installed: mod.installed) != nil else {
            throw Issue.locationChanged
        }
        let destination = newFolder.appending(path: mod.name, directoryHint: .isDirectory)
        try ensureUnused(destination)
        try Self.prepareDirectory(newFolder)
        try manager.moveItem(at: mod.url, to: destination)
    }

    private func mod(at url: URL, installed: Bool) throws -> Mod? {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              let roots = try? layers(in: url), !roots.isEmpty else { return nil }
        return Mod(url: url, installed: installed)
    }

    private func layers(in folder: URL) throws -> [String: URL] {
        var roots: [String: URL] = [:]
        for child in try Self.children(in: folder) {
            let layer = child.lastPathComponent.lowercased()
            guard ["romfs", "exefs", "cheats"].contains(layer) else { continue }
            let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw Issue.linkedContentFolder }
            guard values.isDirectory == true else { continue }
            guard roots[layer] == nil else { throw Issue.duplicateContentFolder(layer) }
            roots[layer] = child
        }
        return roots
    }

    private func verifyTree(_ root: URL) throws {
        var readError: Error?
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let tree = manager.enumerator(at: root, includingPropertiesForKeys: keys, errorHandler: { _, error in
            readError = error
            return false
        }) else { throw Issue.unreadableFolder }
        for case let file as URL in tree {
            let values = try file.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true, values.isRegularFile == true || values.isDirectory == true else {
                throw Issue.unsupportedFile
            }
        }
        if let readError { throw readError }
    }

    private func ensureUnused(_ destination: URL) throws {
        let siblings = try Self.children(in: destination.deletingLastPathComponent())
        guard !siblings.contains(where: { $0.lastPathComponent.caseInsensitiveCompare(destination.lastPathComponent) == .orderedSame }) else {
            throw Issue.nameInUse(destination.lastPathComponent)
        }
    }

    private func validateArchive() throws {
        try Self.checkDirectory(archive)
        try Self.checkDirectory(disabledFolder.deletingLastPathComponent())
    }

    private static func prepareDirectory(_ url: URL) throws {
        try checkDirectory(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private static func children(in url: URL) throws -> [URL] {
        do {
            try checkDirectory(url)
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return []
        }
    }

    private static func checkDirectory(_ url: URL) throws {
        do {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Issue.expectedDirectory }
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
    }
}

import Foundation
import ROMCatalog

public struct EdenGameUpdate: Sendable {
    public let titleID: UInt64
    public let package: URL?

    public init(titleID: UInt64, package: URL?) {
        self.titleID = titleID
        self.package = package
    }
}

public struct EdenGameDLC: Sendable {
    public enum Mode: Sendable {
        case disabled
        case additionalPackages([URL])
    }

    public let titleID: UInt64
    public let mode: Mode

    public init(titleID: UInt64, mode: Mode) {
        self.titleID = titleID
        self.mode = mode
    }
}

struct EdenUpdateSession: Sendable {
    let directory: URL
    let configuration: URL

    static func create(for selection: EdenGameUpdate?, dlc: EdenGameDLC? = nil, game: URL, application: URL,
                       environment: [String: String] = ProcessInfo.processInfo.environment,
                       workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
                       motion: EdenMotionSettings? = nil, renderScale: SwitchRenderScale? = nil) throws -> Self {
        let titleID = (selection?.titleID ?? dlc?.titleID).map { $0 & ~0x1FFF }
        guard titleID != nil || motion != nil || renderScale != nil else {
            throw ModernLaunchError.edenUpdateConfigurationInvalid
        }
        if motion?.port == 0 { throw EdenMotionConfigurationIssue.invalidPort }
        if let selection, let dlc, selection.titleID & ~0x1FFF != dlc.titleID & ~0x1FFF {
            throw EdenContentError.inconsistentTitleIDs
        }
        guard let profile = SwitchSystemProfile(engine: .eden, application: application, environment: environment),
              let original = profile.edenConfiguration, !profile.usesPortableEdenConfiguration else {
            if motion != nil { throw EdenMotionConfigurationIssue.portableProfile }
            if renderScale != nil { throw ModernLaunchError.edenPortableGraphics }
            throw ModernLaunchError.edenPortableUpdate
        }
        let updatePackage = selection?.package?.resolvingSymlinksInPath()
        if let selection {
            if let package = selection.package {
                try SwitchUpdateValidation.check(package, game: game, titleID: selection.titleID, keys: profile.keys)
            } else {
                try SwitchUpdateValidation.checkBaseTitle(selection.titleID, game: game, keys: profile.keys)
            }
        }
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "HandheldEdenUpdate-\(UUID().uuidString)",
                                                         directoryHint: .isDirectory)
        let configuration = directory.appending(path: "Config", directoryHint: .isDirectory)
        let settings = configuration.appending(path: "eden", directoryHint: .isDirectory)
        try files.createDirectory(at: settings, withIntermediateDirectories: true)
        var finished = false
        defer { if !finished { try? files.removeItem(at: directory) } }

        let originalFile = original.appending(path: "qt-config.ini")
        let contents: String
        do { contents = try String(contentsOf: originalFile, encoding: .utf8) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            contents = ""
        }
        let gamePath = game.resolvingSymlinksInPath().path
        let update: EdenUpdateINI.Update?
        if let package = updatePackage {
            let folder = try stagePackage(package, in: directory, as: "Update")
            update = .package(folder)
        } else { update = selection == nil ? nil : .base }

        let dlcSettings: EdenUpdateINI.DLC?
        var explicitPackages: Set<String> = [gamePath]
        if let updatePackage { explicitPackages.insert(updatePackage.path) }
        switch dlc?.mode {
        case .disabled:
            dlcSettings = .disabled
        case .additionalPackages(let packages):
            guard let titleID else { throw ModernLaunchError.edenUpdateConfigurationInvalid }
            var stagedIDs: Set<UInt64> = []
            var directories: [URL] = []
            for input in packages {
                let package = input.resolvingSymlinksInPath()
                guard package.path != gamePath, package.path != updatePackage?.path else {
                    throw EdenContentError.reusedPackage(package)
                }
                guard explicitPackages.insert(package.path).inserted else { continue }
                let entries = try SwitchDLCArchive.inspect(package, keys: profile.keys, titleID: titleID, requireDLCOnly: true)
                for entry in entries where !stagedIDs.insert(entry.titleID).inserted {
                    throw EdenContentError.duplicateContent(entry.titleID)
                }
                let folder = try stagePackage(package, in: directory, as: "DLC-\(directories.count + 1)")
                directories.append(folder)
            }
            dlcSettings = .directories(directories)
        case nil:
            dlcSettings = nil
        }

        let nativeDLC: URL?
        if case .disabled = dlcSettings {
            nativeDLC = nil
        } else if updatePackage != nil, let titleID, profile.keyFinding == .found {
            let roots = EdenUpdateINI.externalDirectories(in: contents, relativeTo: workingDirectory)
            nativeDLC = try stageNativeDLC(from: roots, in: directory, keys: profile.keys, titleID: titleID,
                                           excluding: explicitPackages)
        } else {
            nativeDLC = nil
        }
        let contentINI = try titleID.map {
            try EdenUpdateINI.make(contents, titleID: $0, update: update, dlc: dlcSettings, nativeDLC: nativeDLC)
        } ?? contents
        let sessionINI = motion?.applying(to: contentINI) ?? contentINI
        try sessionINI.write(to: settings.appending(path: "qt-config.ini"), atomically: true, encoding: .utf8)
        for child in ["custom", "input"] {
            let folder = original.appending(path: child, directoryHint: .isDirectory)
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let target = settings.appending(path: child, directoryHint: .isDirectory)
            try files.createDirectory(at: target, withIntermediateDirectories: false)
            let motionProfiles = motion != nil && child == "custom"
                ? EdenMotionSettings.GameConfigurations(game: game, keys: profile.keys, selectedTitleID: titleID)
                : nil
            for entry in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where entry.pathExtension == "ini" {
                let file = entry.resolvingSymlinksInPath()
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let destination = target.appending(path: entry.lastPathComponent)
                if let motion, motionProfiles?.contains(entry) == true {
                    let native = try String(contentsOf: file, encoding: .utf8)
                    try motion.applying(to: native, perGame: true).write(to: destination, atomically: true, encoding: .utf8)
                } else {
                    try files.copyItem(at: file, to: destination)
                }
            }
        }
        if let renderScale {
            try EdenGameGraphics.apply(renderScale, for: game, titleID: titleID, keys: profile.keys,
                                       configuration: settings)
        }
        finished = true
        return Self(directory: directory, configuration: configuration)
    }

    private static func stagePackage(_ package: URL, in directory: URL, as name: String) throws -> URL {
        let files = FileManager.default
        let folder = directory.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let link = folder.appending(path: "Selected.\(package.pathExtension.lowercased())")
        try files.createSymbolicLink(at: link, withDestinationURL: package)
        return folder
    }

    private static func stageNativeDLC(from roots: [URL], in directory: URL, keys: URL, titleID: UInt64,
                                       excluding explicitPackages: Set<String>) throws -> URL? {
        guard !roots.isEmpty else { return nil }
        let files = FileManager.default
        let staging = directory.appending(path: "External DLC", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var extracted: [URL: (suffix: String, package: URL)] = [:]
        var count = 0
        for root in roots {
            var pending = [root]
            var visited: Set<URL> = []
            while let folder = pending.popLast() {
                try Task.checkCancellation()
                let resolvedFolder = folder.resolvingSymlinksInPath().standardizedFileURL
                guard visited.insert(resolvedFolder).inserted,
                      let children = try? files.contentsOfDirectory(at: resolvedFolder, includingPropertiesForKeys: nil) else { continue }
                var subdirectories: [URL] = []
                for entry in children.sorted(by: { $0.lastPathComponent.utf8.lexicographicallyPrecedes($1.lastPathComponent.utf8) }) {
                    let file = entry.resolvingSymlinksInPath().standardizedFileURL
                    guard let properties = try? file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else { continue }
                    if properties.isDirectory == true {
                        subdirectories.append(file)
                    } else if properties.isRegularFile == true {
                        let suffix = entry.pathExtension.lowercased()
                        guard ["nsp", "xci"].contains(suffix), !explicitPackages.contains(file.path) else { continue }
                        // Use distinct temporary names even when source folders contain identical filenames.
                        let name = String(format: "%08d", count)
                        let filtered = staging.appending(path: name + ".nsp")
                        if let retained = extracted[file], retained.suffix == suffix {
                            // The same source can be reached again through nested external roots.
                            try files.createSymbolicLink(at: filtered, withDestinationURL: retained.package)
                        } else {
                            let prepared: SwitchDLCArchive.ExternalDLC
                            do {
                                prepared = try SwitchDLCArchive.prepareExternalDLC(entry, keys: keys, titleID: titleID,
                                                                                   extractingTo: filtered)
                            } catch is SwitchDLCArchive.Issue {
                                continue
                            } catch is SwitchContainerInspection.Issue {
                                continue
                            }
                            switch prepared {
                            case .none: continue
                            case .standalone:
                                let destination = staging.appending(path: name + "." + suffix)
                                try files.createSymbolicLink(at: destination, withDestinationURL: file)
                            case .extracted:
                                extracted[file] = (suffix, filtered)
                            }
                        }
                        count += 1
                    }
                }
                pending.append(contentsOf: subdirectories.reversed())
            }
        }
        return count == 0 ? nil : staging
    }
}

private enum EdenContentError: LocalizedError {
    case inconsistentTitleIDs
    case reusedPackage(URL)
    case duplicateContent(UInt64)

    var errorDescription: String? {
        switch self {
        case .inconsistentTitleIDs: "Eden 的更新和追加内容使用了不同的本体 Title ID。请在游戏库的管理界面核对。"
        case .reusedPackage(let package): "「\(package.lastPathComponent)」已用于本体或更新。请选择单独的 DLC 文件。"
        case .duplicateContent(let id): "所选 DLC 文件中有重复内容（\(String(format: "%016llX", id))）。请停用其中一个文件。"
        }
    }
}

enum EdenUpdateINI {
    enum Update {
        case base
        case package(URL)
    }

    enum DLC {
        case disabled
        case directories([URL])
    }

    private static let installedUpdates = ["Update", "Update (NAND)", "Update (SDMC)"]
    private static let externalPrefix = "Paths\\external_content_dirs\\"
    private static let externalCountKey = "\(externalPrefix)size"

    static func externalDirectories(in ini: String, relativeTo workingDirectory: URL) -> [URL] {
        var lines = ini.components(separatedBy: .newlines)
        var paths: [URL] = []
        EdenINI.edit(&lines, section: "UI") { section in
            let values = Dictionary(section.compactMap(EdenINI.entry).map { ($0.key.lowercased(), $0.value) },
                                    uniquingKeysWith: { _, last in last })
            guard let count = directoryCount(values[externalCountKey.lowercased()]) else { return }
            paths = (0..<count).compactMap { index in
                guard let path = values["\(externalPrefix)\(index + 1)\\path".lowercased()]?
                    .replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "/"),
                    !path.isEmpty else { return nil }
                let folder = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true)
                    : workingDirectory.appending(path: path, directoryHint: .isDirectory)
                return folder.standardizedFileURL
            }
        }
        return paths
    }

    private static func directoryCount(_ value: String?) -> Int? {
        guard let value else { return 0 }
        let count = value.lowercased().hasPrefix("0x") ? Int(value.dropFirst(2), radix: 16) : Int(value)
        return count.flatMap { (0...8192).contains($0) ? $0 : nil }
    }

    static func make(_ ini: String, titleID: UInt64, update: Update?, dlc: DLC? = nil, nativeDLC: URL? = nil) throws -> String {
        var lines = ini.components(separatedBy: .newlines)
        var directories: [URL] = []
        var replaceExternal = false
        if case .package(let directory) = update {
            if let nativeDLC { directories.append(nativeDLC) }
            directories.append(directory)
            replaceExternal = true
        }
        if case .directories(let extraDirectories) = dlc { directories += extraDirectories }
        if !directories.isEmpty {
            try EdenINI.edit(&lines, section: "UI") { section in
                let count: Int
                if replaceExternal {
                    count = 0
                    section.removeAll { EdenINI.entry(in: $0)?.key.lowercased().hasPrefix(externalPrefix.lowercased()) == true }
                } else {
                    let previousCount = section.compactMap(EdenINI.entry).last { $0.key.caseInsensitiveCompare(externalCountKey) == .orderedSame }
                    guard let previous = directoryCount(previousCount?.value) else {
                        throw ModernLaunchError.edenUpdateConfigurationInvalid
                    }
                    count = previous
                    section.removeAll { EdenINI.entry(in: $0)?.key.caseInsensitiveCompare(externalCountKey) == .orderedSame }
                }
                guard directories.count <= 8192 - count else { throw ModernLaunchError.edenUpdateConfigurationInvalid }
                section.append("\(externalCountKey)=\(count + directories.count)")
                for (offset, directory) in directories.enumerated() {
                    section.append("\(externalPrefix)\(count + offset + 1)\\path=\(directory.path)")
                }
            }
        }
        try EdenINI.edit(&lines, section: "DisabledAddOns") { section in
            let values = Dictionary(section.compactMap(EdenINI.entry), uniquingKeysWith: { _, latest in latest })
            let count = Int(values["size"] ?? "0") ?? 0
            guard (0...8192).contains(count) else { throw ModernLaunchError.edenUpdateConfigurationInvalid }
            let index = (0..<count).map { $0 + 1 }.first {
                values["\($0)\\title_id\\default"]?.lowercased() != "true" && UInt64(values["\($0)\\title_id"] ?? "") == titleID
            } ?? (count + 1)
            let prefix = "\(index)\\disabled\\"
            let previousCount = Int(values["\(prefix)size"] ?? "0") ?? 0
            guard (0...8192).contains(previousCount) else { throw ModernLaunchError.edenUpdateConfigurationInvalid }
            var disabled = (0..<previousCount).compactMap { item -> String? in
                let key = "\(prefix)\(item + 1)\\d"
                guard values["\(key)\\default"]?.lowercased() != "true" else { return nil }
                return values[key]
            }
            if let update {
                disabled.removeAll { value in
                    let label = value.replacingOccurrences(of: "\"", with: "")
                    return installedUpdates.contains(label) ||
                        (label.hasPrefix("Update@") && UInt32(label.dropFirst(7)) != nil)
                }
                switch update {
                case .base: disabled.append(contentsOf: installedUpdates)
                case .package: disabled.append(contentsOf: installedUpdates.dropFirst())
                }
            }
            if let dlc {
                disabled.removeAll { $0 == "DLC" || $0 == "\"DLC\"" }
                if case .disabled = dlc { disabled.append("DLC") }
            }
            let titleKey = "\(index)\\title_id"
            section.removeAll { line in
                guard let key = EdenINI.entry(in: line)?.key else { return false }
                return key == "size" || key == titleKey || key == "\(titleKey)\\default" || key.hasPrefix(prefix)
            }
            section.append("size=\(max(count, index))")
            section.append("\(titleKey)=\(titleID)")
            section.append("\(titleKey)\\default=false")
            section.append("\(prefix)size=\(disabled.count)")
            for (offset, label) in disabled.enumerated() {
                let key = "\(prefix)\(offset + 1)\\d"
                section.append("\(key)=\(label)")
                section.append("\(key)\\default=false")
            }
        }
        return lines.joined(separator: "\n")
    }
}

enum EdenINI {
    static func edit(_ lines: inout [String], section: String,
                     update: (inout [String]) throws -> Void) rethrows {
        if let index = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("[\(section)]") == .orderedSame }) {
            let start = index + 1
            let end = lines[start...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") }) ?? lines.endIndex
            var contents = Array(lines[start..<end])
            try update(&contents)
            lines.replaceSubrange(start..<end, with: contents)
        } else {
            var contents: [String] = []
            try update(&contents)
            lines.append(contentsOf: ["", "[\(section)]"] + contents)
        }
    }

    static func entry(in line: String) -> (key: String, value: String)? {
        let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard pair.count == 2 else { return nil }
        return (pair[0].trimmingCharacters(in: .whitespaces), pair[1].trimmingCharacters(in: .whitespaces))
    }
}

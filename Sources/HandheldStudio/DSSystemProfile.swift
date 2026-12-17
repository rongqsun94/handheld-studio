import CryptoKit
import Darwin
import Foundation
import ROMCatalog

struct DSNetworkDNS: Equatable, Sendable {
    let address: String

    init?(_ text: String) {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        let octets = fields.compactMap { field -> UInt8? in
            guard (1...3).contains(field.utf8.count), field.utf8.allSatisfy({ (48...57).contains($0) }) else {
                return nil
            }
            return UInt8(field)
        }
        guard octets.count == 4, octets != [0, 0, 0, 0], octets != [255, 255, 255, 255] else { return nil }
        address = octets.map { String($0) }.joined(separator: ".")
    }
}

struct DSSystemProfile {
    private static let wifiSettings = "melonDS DS/wfcsettings.bin"
    private static let builtInPrefix = "Built-In/"

    let system: URL

    private var root: URL { system.appending(path: "Nintendo DS", directoryHint: .isDirectory) }
    private var selected: URL { root.appending(path: "Selected") }
    private var dnsPreference: URL { root.appending(path: "Custom DNS") }

    var customDNS: DSNetworkDNS? {
        guard let address = try? String(contentsOf: dnsPreference, encoding: .utf8) else { return nil }
        return DSNetworkDNS(address)
    }

    func setCustomDNS(_ value: DSNetworkDNS?) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data((value?.address ?? "").utf8).write(to: dnsPreference, options: .atomic)
    }

    private var selection: String { (try? String(contentsOf: selected, encoding: .utf8)) ?? "" }

    var usesBuiltIn: Bool { selection.hasPrefix(Self.builtInPrefix) }

    private func importedID(from value: String) -> String? {
        let id = value.hasPrefix(Self.builtInPrefix) ? value.dropFirst(Self.builtInPrefix.count) : value[...]
        guard id.utf8.count == 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return String(id)
    }

    var sourceFolder: URL { importedID(from: selection).map(seedFolder) ?? system }

    var selectedImages: DSSystemImages? {
        let value = selection
        guard !value.hasPrefix(Self.builtInPrefix) else { return nil }
        return DSSystemImages(folder: importedID(from: value).map(seedFolder) ?? system)
    }

    func setUseBuiltIn(_ enabled: Bool) throws {
        let id = importedID(from: selection) ?? ""
        let value = enabled ? Self.builtInPrefix + id : id
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(value.utf8).write(to: selected, options: .atomic)
    }

    func install(from folder: URL) throws {
        let accessed = folder.startAccessingSecurityScopedResource()
        defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
        let images = try DSSystemImages(folder: folder).readAvailable()
        guard images.count == DSSystemImages.Kind.allCases.count else {
            throw StudioError("所选目录的 DS 系统资料不完整，请核对两个 BIOS 文件和 DS 模式固件。")
        }
        let id = fingerprint(images)
        try seed(images, at: seedFolder(id))
        try Data(id.utf8).write(to: selected, options: .atomic)
    }

    func workingDirectory(in profile: URL? = nil, language: DSFirmwareLanguage = .firmware) throws -> URL {
        let (id, images) = try workingImages()
        let runtime = (profile ?? root).appending(path: "Runtime", directoryHint: .isDirectory)
        let ordinary = runtime.appending(path: id, directoryHint: .isDirectory)
        let folder = runtime.appending(path: id + language.profileSuffix, directoryHint: .isDirectory)
        try seedRuntime(images, at: folder, reusing: language == .firmware ? nil : ordinary,
                        wifiSource: profile == nil ? system : nil)
        return folder
    }

    func networkWorkingDirectory(for dns: DSNetworkDNS, language: DSFirmwareLanguage = .firmware) throws -> URL {
        let (id, images) = try workingImages()
        let folder = root.appending(path: "Network Runtime/\(id)-DNS-\(dns.address)\(language.profileSuffix)",
                                   directoryHint: .isDirectory)
        let ordinary = root.appending(path: "Runtime/\(id)\(language.profileSuffix)", directoryHint: .isDirectory)
        try seedRuntime(images, at: folder, reusing: ordinary, wifiSource: system)
        return folder
    }

    private func seedRuntime(_ images: [DSSystemImages.Kind: Data], at folder: URL, reusing ordinary: URL?,
                             wifiSource: URL?) throws {
        // melonDS writes firmware on exit. Give each explicit language its own working copy.
        if FileManager.default.fileExists(atPath: folder.path) {
            try seed(images, at: folder)
        } else if let ordinary, FileManager.default.fileExists(atPath: ordinary.path) {
            let workingImages = try DSSystemImages(folder: ordinary).readAvailable()
            let snapshot = images.merging(workingImages) { _, current in current }
            try seed(snapshot, at: folder, wifiSource: ordinary)
        } else {
            try seed(images, at: folder, wifiSource: wifiSource)
        }
    }

    private func workingImages() throws -> (String, [DSSystemImages.Kind: Data]) {
        let images = try selectedImages?.readAvailable() ?? [:]
        return (images.isEmpty ? "Built-In" : fingerprint(images), images)
    }

    private func seedFolder(_ id: String) -> URL {
        root.appending(path: "Imported/\(id)", directoryHint: .isDirectory)
    }

    private func fingerprint(_ images: [DSSystemImages.Kind: Data]) -> String {
        var digest = SHA256()
        for kind in DSSystemImages.Kind.allCases {
            if let image = images[kind] {
                digest.update(data: Data(kind.rawValue.utf8))
                digest.update(data: image)
            }
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func seed(_ images: [DSSystemImages.Kind: Data], at folder: URL,
                      wifiSource: URL? = nil) throws {
        let files = FileManager.default
        if let attributes = try? files.attributesOfItem(atPath: folder.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw StudioError("无法访问 DS 系统资料的工作目录。")
            }
            // Preserve settings already saved into a working firmware image. A missing file
            // can be re-created from its seed without replacing the other profile files.
            for (kind, image) in images {
                let file = folder.appending(path: kind.rawValue)
                if let current = try? files.attributesOfItem(atPath: file.path) {
                    guard current[.type] as? FileAttributeType == .typeRegular else {
                        throw StudioError("无法使用 DS 系统资料的工作文件 \(kind.rawValue)。")
                    }
                } else {
                    do { try image.write(to: file, options: .withoutOverwriting) }
                    catch CocoaError.fileWriteFileExists { }
                }
            }
            return
        }
        let parent = folder.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appending(path: ".ds-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        for (kind, image) in images {
            try image.write(to: stage.appending(path: kind.rawValue))
        }
        if let wifiSource {
            let previous = wifiSource.appending(path: Self.wifiSettings)
            if (try? previous.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 2304,
               let bytes = try? Data(contentsOf: previous), bytes.count == 2304 {
                let output = stage.appending(path: Self.wifiSettings)
                try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: output)
            }
        }
        if renamex_np(stage.path, folder.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            guard code == EEXIST,
                  (try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
    }
}


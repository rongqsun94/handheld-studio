import Foundation
import ROMCatalog
import StudioCoreSupport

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
        try DSWorkingImages.seed(images, at: seedFolder(id), existingImages: .requireRegularFile)
        try Data(id.utf8).write(to: selected, options: .atomic)
    }

    func workingDirectory(in profile: URL? = nil, language: DSFirmwareLanguage = .firmware) throws -> URL {
        let (id, images) = try workingImages()
        let runtime = (profile ?? root).appending(path: "Runtime", directoryHint: .isDirectory)
        let ordinary = runtime.appending(path: id, directoryHint: .isDirectory)
        let folder = runtime.appending(path: id + language.profileSuffix, directoryHint: .isDirectory)
        try DSWorkingImages.seed(images, at: folder, existingImages: .requireRegularFile,
                                 reusing: language == .firmware ? nil : ordinary,
                                 wifiSource: profile == nil ? system : nil)
        return folder
    }

    func networkWorkingDirectory(for dns: DSNetworkDNS, language: DSFirmwareLanguage = .firmware) throws -> URL {
        let (id, images) = try workingImages()
        let folder = root.appending(path: "Network Runtime/\(id)-DNS-\(dns.address)\(language.profileSuffix)",
                                   directoryHint: .isDirectory)
        let ordinary = root.appending(path: "Runtime/\(id)\(language.profileSuffix)", directoryHint: .isDirectory)
        try DSWorkingImages.seed(images, at: folder, existingImages: .requireRegularFile,
                                 reusing: ordinary, wifiSource: system)
        return folder
    }

    private func workingImages() throws -> (String, [DSSystemImages.Kind: Data]) {
        let images = try selectedImages?.readAvailable() ?? [:]
        return (images.isEmpty ? "Built-In" : fingerprint(images), images)
    }

    private func seedFolder(_ id: String) -> URL {
        root.appending(path: "Imported/\(id)", directoryHint: .isDirectory)
    }

    private func fingerprint(_ images: [DSSystemImages.Kind: Data]) -> String {
        DSWorkingImages.fingerprint(images, includingFilenames: true)
    }
}


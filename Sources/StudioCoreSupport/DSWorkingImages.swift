import CryptoKit
import Darwin
import Foundation
import ROMCatalog

public enum DSWorkingImages {
    public enum ExistingImagePolicy {
        case preserve
        case requireRegularFile
    }

    public enum Issue: Error, Equatable {
        case invalidDirectory
        case invalidImage(DSSystemImages.Kind)
    }

    private static let wifiSettings = "melonDS DS/wfcsettings.bin"

    public static func fingerprint(_ images: [DSSystemImages.Kind: Data], includingFilenames: Bool) -> String {
        var digest = SHA256()
        for kind in DSSystemImages.Kind.allCases {
            guard let bytes = images[kind] else { continue }
            if includingFilenames { digest.update(data: Data(kind.rawValue.utf8)) }
            digest.update(data: bytes)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Seeds a writable directory. Only a new directory inherits images and Wi-Fi settings from a previous profile.
    public static func seed(_ images: [DSSystemImages.Kind: Data], at folder: URL,
                            existingImages policy: ExistingImagePolicy, reusing previous: URL? = nil,
                            wifiSource: URL? = nil) throws {
        let files = FileManager.default
        if let attributes = try? files.attributesOfItem(atPath: folder.path) {
            try fillMissingImages(images, at: folder, attributes: attributes, policy: policy)
            return
        }

        let initialImages: [DSSystemImages.Kind: Data]
        let wifiFolder: URL?
        if let previous, files.fileExists(atPath: previous.path) {
            let workingImages = try DSSystemImages(folder: previous).readAvailable()
            initialImages = images.merging(workingImages) { _, current in current }
            wifiFolder = previous
        } else {
            initialImages = images
            wifiFolder = wifiSource
        }

        let parent = folder.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appending(path: ".ds-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        for (kind, image) in initialImages {
            try image.write(to: stage.appending(path: kind.rawValue))
        }
        if let wifi = wifiFolder?.appending(path: wifiSettings),
           (try? wifi.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 2304,
           let bytes = try? Data(contentsOf: wifi), bytes.count == 2304 {
            let output = stage.appending(path: wifiSettings)
            try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: output)
        }
        if try !publish(stage, to: folder) {
            let attributes = try files.attributesOfItem(atPath: folder.path)
            try fillMissingImages(initialImages, at: folder, attributes: attributes, policy: policy)
        }
    }

    private static func fillMissingImages(_ images: [DSSystemImages.Kind: Data], at folder: URL,
                                          attributes: [FileAttributeKey: Any], policy: ExistingImagePolicy) throws {
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Issue.invalidDirectory }
        let files = FileManager.default
        for (kind, image) in images {
            let destination = folder.appending(path: kind.rawValue)
            if let attributes = try? files.attributesOfItem(atPath: destination.path) {
                try validateExistingImage(kind, attributes: attributes, policy: policy)
                continue
            }

            // A concurrent launch may seed the same path. Publish only a complete image, and keep the winner's file.
            let stage = folder.appending(path: ".ds-\(UUID().uuidString)")
            defer { try? files.removeItem(at: stage) }
            try image.write(to: stage, options: .withoutOverwriting)
            if try !publish(stage, to: destination) {
                let attributes = try files.attributesOfItem(atPath: destination.path)
                try validateExistingImage(kind, attributes: attributes, policy: policy)
            }
        }
    }

    private static func validateExistingImage(_ kind: DSSystemImages.Kind, attributes: [FileAttributeKey: Any],
                                              policy: ExistingImagePolicy) throws {
        if policy == .requireRegularFile && attributes[.type] as? FileAttributeType != .typeRegular {
            throw Issue.invalidImage(kind)
        }
    }

    private static func publish(_ stage: URL, to destination: URL) throws -> Bool {
        if renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return true }
        let error = errno
        if error == EEXIST { return false }
        throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
}

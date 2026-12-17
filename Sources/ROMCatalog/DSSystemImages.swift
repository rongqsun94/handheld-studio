import Foundation

public struct DSSystemImages: Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case bios7 = "bios7.bin"
        case bios9 = "bios9.bin"
        case firmware = "firmware.bin"

        fileprivate var biosSize: Int? {
            switch self {
            case .bios7: 16 * 1024
            case .bios9: 4 * 1024
            case .firmware: nil
            }
        }
    }

    public enum Status: String, Codable, Sendable {
        case missing, invalid, available
    }

    private struct Image: Sendable {
        let status: Status
        let location: URL?
    }

    private struct InvalidImage: LocalizedError {
        let kind: Kind

        var errorDescription: String? { "The DS system image \(kind.rawValue) is no longer usable." }
    }

    private struct FirmwareCandidate {
        let location: URL
        let rank: Int
        let standardName: Bool
        let directoryIndex: Int
    }

    private static let firmwareSizes: Set<Int> = [128 * 1024, 256 * 1024, 512 * 1024]
    private static let firmwareHeaderSize = 0x22

    private let images: [Kind: Image]

    public init(folder: URL) {
        let directories = [folder.appending(path: "melonDS DS", directoryHint: .isDirectory), folder]
        images = [
            .bios7: Self.findBIOS(.bios7, directories: directories),
            .bios9: Self.findBIOS(.bios9, directories: directories),
            .firmware: Self.findFirmware(directories: directories),
        ]
    }

    public func status(_ kind: Kind) -> Status { images[kind]?.status ?? .missing }

    public var isComplete: Bool { Kind.allCases.allSatisfy { status($0) == .available } }

    public func readAvailable() throws -> [Kind: Data] {
        var result: [Kind: Data] = [:]
        for kind in Kind.allCases {
            guard let location = images[kind]?.location else { continue }
            // Recheck the bytes, in case a discovered file changed before the caller copied it.
            guard let size = Self.regularSize(of: location),
                  kind.biosSize.map({ size == $0 }) ?? Self.firmwareSizes.contains(size) else {
                throw InvalidImage(kind: kind)
            }
            let maxSize = kind.biosSize ?? 512 * 1024
            let data = try Self.read(atMost: maxSize + 1, from: location)
            let usable = kind.biosSize.map { data.count == $0 }
                ?? (Self.firmwareSizes.contains(data.count) && Self.firmwareRank(data, fileSize: data.count) != nil)
            guard usable else { throw InvalidImage(kind: kind) }
            result[kind] = data
        }
        return result
    }

    private static func findBIOS(_ kind: Kind, directories: [URL]) -> Image {
        var seen = false
        for directory in directories {
            let candidate = directory.appending(path: kind.rawValue)
            if (try? FileManager.default.attributesOfItem(atPath: candidate.path)) != nil { seen = true }
            if let size = regularSize(of: candidate), size == kind.biosSize {
                return Image(status: .available, location: candidate)
            }
        }
        return Image(status: seen ? .invalid : .missing, location: nil)
    }

    private static func findFirmware(directories: [URL]) -> Image {
        var candidates: [FirmwareCandidate] = []
        var seen = false
        for (index, directory) in directories.enumerated() {
            let entries = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                        includingPropertiesForKeys: nil)) ?? []
            for entry in entries where entry.pathExtension.lowercased() != "bak" {
                let standardName = entry.lastPathComponent.lowercased() == Kind.firmware.rawValue
                if standardName { seen = true }
                guard let size = regularSize(of: entry), firmwareSizes.contains(size) else { continue }
                seen = true
                guard let head = try? read(atMost: firmwareHeaderSize, from: entry),
                      let rank = firmwareRank(head, fileSize: size) else {
                    continue
                }
                candidates.append(FirmwareCandidate(location: entry, rank: rank, standardName: standardName,
                                                    directoryIndex: index))
            }
        }

        // Give DS profiles priority and prefer the working copy's conventional name within that group.
        let best = candidates.min {
            ($0.rank, $0.standardName ? 0 : 1, $0.directoryIndex, $0.location.path) <
            ($1.rank, $1.standardName ? 0 : 1, $1.directoryIndex, $1.location.path)
        }
        return Image(status: best != nil ? .available : (seen ? .invalid : .missing), location: best?.location)
    }

    private static func regularSize(of url: URL) -> Int? {
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, FileManager.default.isReadableFile(atPath: resolved.path) else { return nil }
        return values.fileSize
    }

    // Firmware headers follow the pinned melonDS DS layout. MELN is a generated profile, so it
    // cannot be paired with external BIOS files by that core.
    private static func firmwareRank(_ data: Data, fileSize: Int) -> Int? {
        let header = Array(data.prefix(firmwareHeaderSize))
        guard header.count == firmwareHeaderSize, header[0x1e] == 0xff, header[0x1f] == 0xff,
              !header[8..<12].elementsEqual("MELN".utf8) else { return nil }
        // melonDS accesses both user blocks and Wi-Fi settings through these offsets.
        let userOffset = 8 * (Int(header[0x20]) | Int(header[0x21]) << 8)
        guard userOffset >= 0xa00, userOffset + 0x200 <= fileSize else { return nil }
        switch header[0x1d] {
        case 0xff, 0x20: return header[8..<11].elementsEqual("MAC".utf8) ? 0 : nil
        case 0x43, 0x63: return 1
        case 0x57: return 2
        default: return nil
        }
    }

    private static func read(atMost limit: Int, from url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var result = Data()
        while result.count < limit,
              let bytes = try file.read(upToCount: limit - result.count), !bytes.isEmpty {
            result.append(bytes)
        }
        return result
    }
}

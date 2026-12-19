import AppKit
import Foundation
import ROMCatalog
import StudioCoreSupport

struct Snapshot: Codable {
    let coreID: String
    let romID: String
    let date: Date
    let bytes: Data
    let preview: Data?
    var allowsThreeDSBackupSwitch: Bool? = nil
    var coreStateFormat: CoreStateFormat? = nil
}

extension Snapshot {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: SnapshotMetadata.CodingKeys.self)
        let metadata = try SnapshotMetadata(fields)
        self.init(coreID: metadata.coreID, romID: metadata.romID, date: metadata.date,
                  bytes: try fields.decode(Data.self, forKey: .bytes), preview: metadata.preview,
                  allowsThreeDSBackupSwitch: metadata.allowsThreeDSBackupSwitch, coreStateFormat: metadata.coreStateFormat)
    }
}

private struct SnapshotMetadata: Decodable {
    enum CodingKeys: CodingKey { case coreID, romID, date, bytes, preview, allowsThreeDSBackupSwitch, coreStateFormat }

    let coreID: String
    let romID: String
    let date: Date
    let preview: Data?
    let allowsThreeDSBackupSwitch: Bool?
    let coreStateFormat: CoreStateFormat?

    init(from decoder: Decoder) throws {
        try self.init(decoder.container(keyedBy: CodingKeys.self))
    }

    init(_ fields: KeyedDecodingContainer<CodingKeys>) throws {
        coreID = try fields.decode(String.self, forKey: .coreID)
        romID = try fields.decode(String.self, forKey: .romID)
        date = try fields.decode(Date.self, forKey: .date)
        preview = try? fields.decode(Data.self, forKey: .preview)
        allowsThreeDSBackupSwitch = try fields.decodeIfPresent(Bool.self, forKey: .allowsThreeDSBackupSwitch)
        coreStateFormat = try fields.decodeIfPresent(CoreStateFormat.self, forKey: .coreStateFormat)
    }
}

struct SnapshotSlot: Identifiable {
    let id: Int
    let date: Date
    let preview: NSImage?
}

enum SnapshotRequestIssue: Error, Equatable {
    case loadUnsupported
    case alternateBackupUnavailable
}

struct SnapshotLocations {
    let paths: StudioPaths
    let game: Game
    let gameBoyModel: GameBoyModel
    let updateID: String?
    let networkID: String?

    func url(for slot: Int, alternateThreeDSBackup: Bool) -> URL {
        let folder: URL
        let isCompressed = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
        if game.platform == .ds, game.dsSaveProfile != nil {
            let profile = paths.dsBatteryDirectory(game)
            folder = game.slot2.map { profile.appending(path: "Slot-2/\($0.id.uuidString)") } ?? profile
        } else if game.platform == .threeDS, isCompressed != alternateThreeDSBackup {
            folder = paths.gameDirectory(game).appending(path: "Compressed States", directoryHint: .isDirectory)
        } else {
            folder = game.slot2.map { paths.slot2Directory(game, cartridge: $0) } ?? paths.gameDirectory(game)
        }
        let states: URL
        if let updateID {
            states = folder.appending(path: "3DS Update States/\(updateID)", directoryHint: .isDirectory)
        } else if let model = gameBoyModel.stateKey {
            states = folder.appending(path: "Game Boy States/\(model)", directoryHint: .isDirectory)
        } else if let networkID {
            states = folder.appending(path: "DS Network States/\(networkID)", directoryHint: .isDirectory)
        } else {
            states = folder
        }
        return states.appendingPathComponent("Slot \(slot).state")
    }

    func previews(compatibility: StateCompatibility, acceptedROMs: Set<String>,
                  alternateThreeDSBackup: Bool) -> [SnapshotStore.SlotPreview] {
        guard !acceptedROMs.isEmpty else { return [] }
        let store = SnapshotStore(compatibility: compatibility, acceptedROMs: acceptedROMs,
                                  alternateThreeDSBackup: alternateThreeDSBackup)
        return (1...3).compactMap { store.preview(of: $0, at: url(for: $0, alternateThreeDSBackup: alternateThreeDSBackup)) }
    }
}

/// Slot locations belong to the playback profile. The file and its preview share one compatibility rule.
struct SnapshotStore: Sendable {
    enum Failure: Error, Equatable {
        case missing, malformed, incompatible
    }

    let compatibility: StateCompatibility
    let acceptedROMs: Set<String>
    let alternateThreeDSBackup: Bool

    // Allow four-times internal resolution even when a 3DS preview contains both eyes.
    private static let maximumPreviewDimension = 4096
    private static let maximumPreviewBytes = 32 * 1024 * 1024
    // Legacy JSONEncoder output can escape every slash in both base64 fields.
    private static let maximumFileBytes = 8 * ((CoreSessionData.maximumBytes + maximumPreviewBytes) / 3 + 2) + 64 * 1024

    struct Destination: Sendable {
        let location: URL
        let coreID: String
        let romID: String
        let allowsThreeDSBackupSwitch: Bool?
        let coreStateFormat: CoreStateFormat?

        func write(state: Data, picture: CGImage?) throws -> WrittenPreview {
            let date = Date.now
            let preview = picture.flatMap(SnapshotStore.encodePreview)
            let snapshot = Snapshot(coreID: coreID, romID: romID, date: date, bytes: state, preview: preview,
                                    allowsThreeDSBackupSwitch: allowsThreeDSBackupSwitch, coreStateFormat: coreStateFormat)
            try SnapshotStore.write(snapshot, to: location)
            return WrittenPreview(date: date, picture: preview == nil ? nil : picture)
        }
    }

    struct WrittenPreview: Sendable {
        let date: Date
        let picture: CGImage?
    }

    struct Load: Sendable {
        let bytes: Data
        let picture: CGImage?
    }

    struct SlotPreview: Sendable {
        let id: Int
        let date: Date
        let picture: CGImage?

        @MainActor func makeSlot() -> SnapshotSlot {
            SnapshotSlot(id: id, date: date, preview: picture.map { NSImage(cgImage: $0, size: .zero) })
        }
    }

    static func write(_ snapshot: Snapshot, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
    }

    func read(from url: URL) throws -> Snapshot {
        let data = try Self.readContents(url)
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              SnapshotFile.isValidStateByteCount(snapshot.bytes.count) else {
            throw Failure.malformed
        }
        guard accepts(coreID: snapshot.coreID, stateFormat: snapshot.coreStateFormat, romID: snapshot.romID,
                      allowsThreeDSBackupSwitch: snapshot.allowsThreeDSBackupSwitch) else {
            throw Failure.incompatible
        }
        return snapshot
    }

    func prepareLoad(from url: URL) throws -> Load {
        let snapshot = try read(from: url)
        return Load(bytes: snapshot.bytes, picture: snapshot.preview.flatMap(Self.decodePreview))
    }

    func preview(of slot: Int, at url: URL) -> SlotPreview? {
        guard let data = try? Self.readContents(url),
              let snapshot = try? JSONDecoder().decode(SnapshotMetadata.self, from: data),
              accepts(coreID: snapshot.coreID, stateFormat: snapshot.coreStateFormat, romID: snapshot.romID,
                      allowsThreeDSBackupSwitch: snapshot.allowsThreeDSBackupSwitch) else { return nil }
        return SlotPreview(id: slot, date: snapshot.date, picture: snapshot.preview.flatMap(Self.decodePreview))
    }

    private static func readContents(_ url: URL) throws -> Data {
        do {
            return try SnapshotFile.read(url, maximumBytes: maximumFileBytes)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw Failure.missing
        } catch SnapshotFile.Issue.invalidFile {
            throw Failure.malformed
        }
    }

    private static func encodePreview(_ picture: CGImage) -> Data? {
        guard (1...maximumPreviewDimension).contains(picture.width), (1...maximumPreviewDimension).contains(picture.height),
              let preview = SnapshotPreview.encode(picture), preview.count <= maximumPreviewBytes else { return nil }
        return preview
    }

    private static func decodePreview(_ data: Data) -> CGImage? {
        guard data.count <= maximumPreviewBytes else { return nil }
        return SnapshotPreview.decode(data, maximumWidth: maximumPreviewDimension, maximumHeight: maximumPreviewDimension)
    }

    private func accepts(coreID: String, stateFormat: CoreStateFormat?, romID: String, allowsThreeDSBackupSwitch: Bool?) -> Bool {
        acceptedROMs.contains(romID) && compatibility.snapshotMatch(coreID, stateFormat: stateFormat) != .incompatible &&
            (!alternateThreeDSBackup || allowsThreeDSBackupSwitch != false)
    }
}

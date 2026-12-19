import CoreGraphics
import Foundation

/// Preserves the original iPad plist keys and stores the preview in the same atomic write.
struct SoftwareQuickSaveStore {
    private struct Payload: Codable {
        let configurationID: String
        let data: Data
        let preview: Data?
        let coreStateContract: String?

        private enum CodingKeys: CodingKey { case configurationID, data, preview, coreStateContract }

        init(configurationID: String, data: Data, preview: Data?, coreStateContract: String?) {
            self.configurationID = configurationID
            self.data = data
            self.preview = preview
            self.coreStateContract = coreStateContract
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            configurationID = try values.decode(String.self, forKey: .configurationID)
            data = try values.decode(Data.self, forKey: .data)
            preview = try? values.decode(Data.self, forKey: .preview)
            coreStateContract = try values.decodeIfPresent(String.self, forKey: .coreStateContract)
        }
    }

    private static let maximumPreviewWidth = 512
    private static let maximumPreviewHeight = 768
    private static let maximumPreviewBytes = 2 * 1024 * 1024
    private static let maximumFileBytes = CoreSessionData.maximumBytes + maximumPreviewBytes + 4096

    let url: URL
    var exists: Bool { FileManager.default.isReadableFile(atPath: url.path) }

    func write(_ state: Data, preview: Data?, configurationID: String,
               compatibility: IPadCoreStateCompatibility? = nil) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = Payload(configurationID: configurationID, data: state, preview: preview,
                              coreStateContract: compatibility?.identifier)
        try encoder.encode(payload).write(to: url, options: .atomic)
    }

    func read(configurationID: String, compatibility: IPadCoreStateCompatibility? = nil) throws -> (state: Data, preview: Data?) {
        let contents: Data
        do {
            contents = try SnapshotFile.read(url, maximumBytes: Self.maximumFileBytes)
        } catch SnapshotFile.Issue.invalidFile {
            throw SoftwareEmulationError.invalidState
        }
        guard let payload = try? PropertyListDecoder().decode(Payload.self, from: contents),
              SnapshotFile.isValidStateByteCount(payload.data.count) else { throw SoftwareEmulationError.invalidState }
        guard payload.configurationID == configurationID ||
              compatibility?.accepts(stored: payload.configurationID, contract: payload.coreStateContract,
                                     for: configurationID) == true else { throw SoftwareEmulationError.incompatibleState }
        return (payload.data, payload.preview)
    }

    static func encodePreview(_ image: CGImage) -> Data? {
        guard image.width <= maximumPreviewWidth, image.height <= maximumPreviewHeight,
              let data = SnapshotPreview.encode(image), data.count <= maximumPreviewBytes else { return nil }
        return data
    }

    static func decodePreview(_ data: Data) -> CGImage? {
        guard data.count <= maximumPreviewBytes else { return nil }
        return SnapshotPreview.decode(data, maximumWidth: maximumPreviewWidth, maximumHeight: maximumPreviewHeight)
    }
}

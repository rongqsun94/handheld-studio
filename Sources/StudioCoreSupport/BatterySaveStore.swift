import Foundation
import RetroBridge

/// Last persisted cartridge data and an atomic writer for a core owned by one worker.
public struct BatterySaveStore: Sendable {
    public typealias MemoryTarget = (id: UInt32, url: URL)

    public struct WriteFailure: LocalizedError, Sendable {
        public let destination: URL
        public let cause: any Error

        // Legacy callers that display only the error's description keep the file system detail.
        public var errorDescription: String? { cause.localizedDescription }
    }

    public struct ImportedGBAClock: Sendable {
        public let bytes: Data
        public let loaded: Bool

        public init(bytes: Data, loaded: Bool) {
            self.bytes = bytes
            self.loaded = loaded
        }
    }

    public enum GBAClockStorage: Sendable {
        case none
        case separate(URL, embedded: ImportedGBAClock? = nil)
        case embedded([UInt32: ImportedGBAClock])
    }

    public var lastWritten: [UInt32: Data]
    var lastSeparateClock: Data?

    public init(lastWritten: [UInt32: Data] = [:]) {
        self.lastWritten = lastWritten
    }

    /// A failed write leaves the successful entries from this checkpoint recorded.
    public mutating func checkpoint(from core: OpaquePointer, targets: [MemoryTarget],
                                    gbaClocks: GBAClockStorage = .none) throws {
        if let failure = checkpointFailure(from: core, targets: targets, gbaClocks: gbaClocks) { throw failure }
    }

    package mutating func checkpointFailure(from core: OpaquePointer, targets: [MemoryTarget],
                                            gbaClocks: GBAClockStorage) -> WriteFailure? {
        if case .separate(let url, let embedded?) = gbaClocks, embedded.loaded, lastSeparateClock == nil {
            // Preserve the only durable RTC until the sidecar can replace it.
            let clock = Self.readGBAClock(id: 0, from: core) ?? embedded.bytes
            if let failure = checkpointSeparateClock(clock, to: url) { return failure }
        }
        for (id, url) in targets {
            guard var bytes = CoreSessionData.readMemory(id, from: core) else { continue }
            if id == 0, case .separate(_, let embedded?) = gbaClocks, !embedded.loaded,
               let previous = lastWritten[id], previous.count == ClassicBattery.gbaClockedSize,
               bytes.count <= ClassicBattery.gbaLinkSize {
                // Preserve an unhandled trailer and any unused Flash capacity alongside native RAM changes.
                bytes.append(previous.dropFirst(bytes.count))
            } else if id == 0 || id == 3, bytes.count == ClassicBattery.gbaLinkSize {
                switch gbaClocks {
                case .none:
                    break
                case .separate where id == 0:
                    bytes = shorterNativeGBABytes(bytes, for: id) ?? bytes
                case .separate:
                    break
                case .embedded(let imported):
                    bytes = shorterNativeGBABytes(bytes, for: id) ??
                        Self.embeddingGBAClock(in: bytes, id: id, imported: imported[id], from: core)
                }
            }
            if bytes != lastWritten[id] {
                if let failure = Self.write(bytes, to: url) { return failure }
                lastWritten[id] = bytes
            }
        }
        if case .separate(let url, let embedded) = gbaClocks,
           embedded?.loaded != false || lastSeparateClock != nil,
           let bytes = Self.readGBAClock(id: 0, from: core) {
            return checkpointSeparateClock(bytes, to: url)
        }
        return nil
    }

    private mutating func checkpointSeparateClock(_ bytes: Data, to url: URL) -> WriteFailure? {
        guard bytes != lastSeparateClock else { return nil }
        if let failure = Self.write(bytes, to: url) { return failure }
        lastSeparateClock = bytes
        return nil
    }

    private static func write(_ bytes: Data, to url: URL) -> WriteFailure? {
        do { try bytes.write(to: url, options: .atomic) }
        catch { return WriteFailure(destination: url, cause: error) }
        return nil
    }

    public static func restoreGBAClock(_ bytes: Data?, id: UInt32, into core: OpaquePointer,
                                       resetMissing: Bool = false) -> Bool {
        let player: UInt32 = id == 0 ? 0 : 1
        let loaded = bytes?.withUnsafeBytes { buffer in
            rb_load_gba_rtc_for_player(core, player, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
        } ?? false
        if resetMissing, !loaded {
            _ = rb_load_gba_rtc_for_player(core, player, nil, 0)
        }
        return loaded
    }

    public static func embeddingGBAClock(in bytes: Data, id: UInt32, imported: ImportedGBAClock?,
                                         from core: OpaquePointer) -> Data {
        if imported?.loaded != false, let clock = readGBAClock(id: id, from: core) {
            return ClassicBattery.gbaSave(bytes, clock: clock)
        }
        return ClassicBattery.gbaSave(bytes, clock: imported?.bytes)
    }

    private static func readGBAClock(id: UInt32, from core: OpaquePointer) -> Data? {
        let player: UInt32 = id == 0 ? 0 : 1
        var bytes = Data(count: ClassicBattery.gbaClockSize)
        let saved = bytes.withUnsafeMutableBytes {
            rb_save_gba_rtc_for_player(core, player, $0.baseAddress, $0.count)
        }
        return saved ? bytes : nil
    }

    private func shorterNativeGBABytes(_ bytes: Data, for id: UInt32) -> Data? {
        guard let size = lastWritten[id]?.count, size < bytes.count else { return nil }
        // A core can report Flash capacity before discovering the cartridge's native size.
        return ClassicBattery.normalize(bytes, isGameBoyAdvance: true, expectedSize: size)
    }
}

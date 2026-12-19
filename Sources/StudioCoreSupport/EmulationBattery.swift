import Foundation
import RetroBridge
import ROMCatalog

/// Cartridge RAM and clock storage for a software core owned by the emulation worker.
struct EmulationBattery: Sendable {
    private static let files: [(id: UInt32, name: String)] = [(0, "Game.sav"), (1, "Game.rtc")]
    private static let gbaClock = "GBA Clock"

    let folder: URL
    let platform: ROMPlatform
    private var store = BatterySaveStore()
    private var embeddedGBAClock: BatterySaveStore.ImportedGBAClock?

    init(folder: URL, platform: ROMPlatform) {
        self.folder = folder
        self.platform = platform
    }

    mutating func restore(into session: OpaquePointer) throws {
        var embedded: Data?
        for file in Self.files {
            let size = rb_memory_size(session, file.id)
            let gba = platform == .gba && file.id == 0
            let restore = CartridgeSaveRestore(expectedSize: size, isGameBoyAdvance: gba)
            guard let prepared = try read(file.name, using: { try restore.readIfPresent($0) }) else { continue }
            guard prepared.write(to: session, id: file.id) else {
                throw SoftwareEmulationError.incompatibleBattery(file.name)
            }
            store.lastWritten[file.id] = prepared.stored
            if gba { embedded = prepared.gbaClock }
        }
        guard platform == .gba else { return }
        let separateClock = try read(Self.gbaClock) { url in
            try CartridgeSaveFile.readIfPresent(url) { size in
                guard size > 0 else { return false }
                guard size == ClassicBattery.gbaClockSize else { throw SoftwareEmulationError.invalidGBAClock }
                return true
            }
        }
        if let bytes = separateClock {
            guard BatterySaveStore.restoreGBAClock(bytes, id: 0, into: session) else {
                throw SoftwareEmulationError.invalidGBAClock
            }
            store.lastSeparateClock = bytes
            embeddedGBAClock = embedded.map { .init(bytes: $0, loaded: false) }
        } else if let embedded {
            let loaded = BatterySaveStore.restoreGBAClock(embedded, id: 0, into: session)
            embeddedGBAClock = .init(bytes: embedded, loaded: loaded)
        }
    }

    mutating func checkpoint(_ session: OpaquePointer) -> BatterySaveStore.WriteFailure? {
        let targets = Self.files.map { ($0.id, folder.appending(path: $0.name)) }
        let layout: BatterySaveStore.GBAClockStorage = platform == .gba
            ? .separate(folder.appending(path: Self.gbaClock), embedded: embeddedGBAClock) : .none
        return store.checkpointFailure(from: session, targets: targets, gbaClocks: layout)
    }

    private func read<Contents>(_ name: String, using load: (URL) throws -> Contents?) throws -> Contents? {
        do {
            return try load(folder.appending(path: name))
        } catch CartridgeSaveFile.Issue.invalidFile, CartridgeSaveRestore.Issue.incompatibleMemory {
            throw SoftwareEmulationError.incompatibleBattery(name)
        } catch CartridgeSaveFile.Issue.invalidLength, CartridgeSaveFile.Issue.changed {
            throw SoftwareEmulationError.invalidBatterySize
        }
    }
}

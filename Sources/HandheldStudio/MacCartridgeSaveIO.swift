import Darwin
import Foundation
import StudioCoreSupport

enum MacCartridgeSaveImport: Sendable {
    struct RecoveryRequired: Error {
        let cause: any Error
        let restoredMemory: Bool
        let backupError: (any Error)?
    }

    struct Cartridge: Sendable {
        let memory: Data
        let stored: Data
        let resetsGBAClock: Bool
        let reseedsDSMemory: Bool

        func install(in core: OpaquePointer, target: URL, previousMemory: Data,
                     checkpoint: MacBatteryCheckpoint.Plan, preserveIncompatibleSave: Bool) throws {
            let backup = target.deletingLastPathComponent().appending(path: "Before import.sav")
            let previousBackup: Data?
            do { previousBackup = try Data(contentsOf: backup, options: .mappedIfSafe) }
            catch CocoaError.fileReadNoSuchFile { previousBackup = nil }
            catch CocoaError.fileNoSuchFile { previousBackup = nil }

            let backupData: Data
            if preserveIncompatibleSave, FileManager.default.fileExists(atPath: target.path) {
                // Keep the original bytes, even when the core rejected their size.
                backupData = try Data(contentsOf: target, options: .mappedIfSafe)
            } else {
                backupData = checkpoint.previous[0] ?? checkpoint.embeddingGBAClock(in: previousMemory, id: 0, from: core)
            }
            try backupData.write(to: backup, options: .atomic)

            var changedMemory = false
            do {
                guard CoreSessionData.writeMemory(memory, id: 0, to: core) else {
                    throw MacCartridgeSaveError.writeMemoryFailed
                }
                changedMemory = true
                try stored.write(to: target, options: .atomic)
            } catch {
                let cause = error
                let restoredMemory = !changedMemory || CoreSessionData.writeMemory(previousMemory, id: 0, to: core)
                do {
                    if let previousBackup {
                        try previousBackup.write(to: backup, options: .atomic)
                    } else {
                        try FileManager.default.removeItem(at: backup)
                    }
                } catch {
                    throw RecoveryRequired(cause: cause, restoredMemory: restoredMemory, backupError: error)
                }
                guard restoredMemory else {
                    throw RecoveryRequired(cause: cause, restoredMemory: false, backupError: nil)
                }
                throw cause
            }
        }
    }

    case gameBoy(battery: Data, clock: Data?)
    case cartridge(Cartridge)

    static func read(from url: URL, platform: Platform, memorySize: Int, supportsMBC3: Bool) throws -> Self {
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw MacCartridgeSaveError.invalidSourceFile }

        let length = Int(info.st_size)
        let isDS = platform == .ds
        let acceptsGBAClock = platform == .gba && memorySize == ClassicBattery.gbaLinkSize
        let gbaWithClock = acceptsGBAClock && length == ClassicBattery.gbaClockedSize
        let gbWithClock = supportsMBC3 && ClassicRTC.mbc3FooterSizes.contains(length - memorySize)
        guard isDS ? (1...DSSaveImport.maximumFileSize).contains(length)
            : (length == memorySize || gbaWithClock || gbWithClock) else {
            throw MacCartridgeSaveError.sizeMismatch
        }
        guard let bytes = try file.read(upToCount: length), bytes.count == length,
              try file.read(upToCount: 1)?.isEmpty != false else {
            throw MacCartridgeSaveError.sourceSizeChanged
        }
        if supportsMBC3 {
            let clock = gbWithClock ? ClassicRTC.importMBC3Footer(Data(bytes.dropFirst(memorySize))) : nil
            if gbWithClock, clock == nil { throw MacCartridgeSaveError.invalidGameBoyClock }
            return .gameBoy(battery: Data(bytes.prefix(memorySize)), clock: clock)
        }

        let memory: Data
        if isDS {
            memory = try DSSaveImport.decode(bytes, expectedSize: memorySize)
        } else {
            guard let normalized = ClassicBattery.normalize(bytes, platform: platform, expectedSize: memorySize) else {
                throw MacCartridgeSaveError.sizeMismatch
            }
            memory = normalized
        }
        return .cartridge(.init(memory: memory, stored: acceptsGBAClock ? bytes : memory,
                               resetsGBAClock: acceptsGBAClock, reseedsDSMemory: isDS))
    }
}

struct MacCartridgeSaveExport: Sendable {
    let data: Data
    let hasMBC3Footer: Bool

    static func capture(in core: OpaquePointer, id: UInt32, includesMBC3: Bool,
                        checkpoint: MacBatteryCheckpoint.Plan) throws -> Self {
        guard let memory = CoreSessionData.readMemory(id, from: core) else {
            throw MacCartridgeSaveError.noExportableSave
        }
        var output = checkpoint.embeddingGBAClock(in: memory, id: id, from: core)
        guard includesMBC3, let native = CoreSessionData.readMemory(1, from: core),
              native.count == ClassicRTC.Format.mgba.byteCount else {
            return Self(data: output, hasMBC3Footer: false)
        }
        guard let footer = ClassicRTC.exportMBC3Footer(native) else {
            throw MacCartridgeSaveError.cannotExportGameBoyClock
        }
        output.append(footer)
        return Self(data: output, hasMBC3Footer: true)
    }

    func write(to url: URL, activeTargets: [BatterySaveStore.MemoryTarget], playerMemoryID: UInt32) throws {
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        let destination = url.resolvingSymlinksInPath().standardizedFileURL
        var destinationInfo = stat()
        let destinationExists = stat(destination.path, &destinationInfo) == 0
        for target in activeTargets where hasMBC3Footer || target.id != playerMemoryID {
            let active = target.url.resolvingSymlinksInPath().standardizedFileURL
            var activeInfo = stat()
            guard destination.path == active.path ||
                (destinationExists && stat(active.path, &activeInfo) == 0 &&
                 destinationInfo.st_dev == activeInfo.st_dev && destinationInfo.st_ino == activeInfo.st_ino) else { continue }
            if hasMBC3Footer { throw MacCartridgeSaveError.clockedExportOverwritesActiveSave }
            throw MacCartridgeSaveError.exportOverwritesOtherActiveSave(name: target.url.lastPathComponent)
        }
        try data.write(to: url, options: .atomic)
    }
}

extension MacBatteryCheckpoint.Plan {
    func embeddingGBAClock(in memory: Data, id: UInt32, from core: OpaquePointer) -> Data {
        guard case .embedded(let imported) = gbaClocks, id == 0 || id == 3,
              memory.count == ClassicBattery.gbaLinkSize else { return memory }
        return BatterySaveStore.embeddingGBAClock(in: memory, id: id, imported: imported[id], from: core)
    }
}

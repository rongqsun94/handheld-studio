import CoreGraphics
import Foundation
import RetroBridge
import ROMCatalog

public enum SoftwareEmulationError: Error, Sendable {
    case alreadyRunning, inactive, unsupportedPlatform
    case invalidBundledCoreManifest(ROMPlatform)
    case launchFailed(String, needsDSSystemFiles: Bool)
    case dsBootFailed(DSBootIssue, diagnostic: String)
    case dsLaunchFailed(DSNativeLaunchFailure)
    case halted(CoreFrameExecution.Failure)
    case incompatibleBattery(String), invalidBatterySize, invalidGBAClock
    case saveUnsupported, saveFailed, invalidState, incompatibleState, loadFailed
    case invalidCheat, tooManyCheats, cheatsUnsupported, cheatApplicationFailed

    static func launchFailure(diagnostic: String, platform: ROMPlatform,
                              native: RBDSLaunchDiagnostic? = nil) -> Self {
        guard platform == .nds else { return .launchFailed(diagnostic, needsDSSystemFiles: false) }
        if let native, let failure = DSNativeLaunchFailure(native, legacyDiagnostic: diagnostic) {
            if let bootIssue = failure.bootIssue { return .dsBootFailed(bootIssue, diagnostic: diagnostic) }
            return .dsLaunchFailed(failure)
        }
        if let issue = DSBootIssue(coreDiagnostic: diagnostic) { return .dsBootFailed(issue, diagnostic: diagnostic) }
        let needsImages = diagnostic.localizedCaseInsensitiveContains("secure area") ||
                          diagnostic.localizedCaseInsensitiveContains("bios")
        return .launchFailed(diagnostic, needsDSSystemFiles: needsImages)
    }
}

public struct EmulationCheat: Codable, EmulationCheatEntry, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let code: String
    public var enabled: Bool

    public init(id: UUID = UUID(), title: String, code: String, enabled: Bool) {
        self.id = id
        self.title = title
        self.code = code
        self.enabled = enabled
    }
}

public struct EmulationInput: Sendable {
    public var buttons: UInt16
    public var touchX: Int16
    public var touchY: Int16
    public var touchDown: Bool

    public init(buttons: UInt16 = 0, touchX: Int16 = 0, touchY: Int16 = 0, touchDown: Bool = false) {
        self.buttons = buttons
        self.touchX = touchX
        self.touchY = touchY
        self.touchDown = touchDown
    }
}

/// Owns a core and its files. Construct, use, and release only on the worker queue.
final class SoftwareEmulationSession {
    private struct RestoredVideo {
        let bridgeSequence: UInt64
        let preview: Data?
    }

    let id: UUID
    let platform: ROMPlatform
    var sampleRate: Double { core.metadata.sampleRate }
    var framesPerSecond: Double { core.metadata.framesPerSecond }
    var supportsCheats: Bool { core.metadata.supportsCheats }
    private(set) var cheats: [EmulationCheat] = []
    private(set) var stateRevision: UInt64 = 0
    private let core: EmulationCoreSession
    private var handle: OpaquePointer { core.handleOnWorker }
    private let folder: URL
    private let quickSave: SoftwareQuickSaveStore
    private let configurationID: String
    private let quickSaveCompatibility: IPadCoreStateCompatibility?
    private var sequence: UInt64?
    private var restoredVideo: RestoredVideo?
    private var battery: EmulationBattery

    var hasSaveState: Bool { quickSave.exists }
    private var cheatsURL: URL { folder.appending(path: "Cheats.json") }

    init(_ configuration: SoftwareEmulationWorker.Configuration) throws {
        precondition(EmulationThread.shared.isCurrent, "Software sessions belong to the emulation thread")
        let platform = configuration.platform
        switch platform {
        case .gb, .gbc, .gba, .nds: break
        default: throw SoftwareEmulationError.unsupportedPlatform
        }
        let folder = configuration.saveFolder
        let (system, systemID) = try Self.prepareSystem(in: folder, platform: platform,
                                                       source: configuration.dsImagesFolder)
        let core = configuration.core.path
        let rom = configuration.rom.path
        let opened = try EmulationCoreSession.open {
            var diagnostic = [CChar](repeating: 0, count: 1024)
            var native = RBDSLaunchDiagnostic()
            let candidate: OpaquePointer?
            if platform == .nds {
                candidate = rb_create_ds_with_diagnostic(core, rom, nil, nil, system.path, folder.path, true, 1, nil, nil,
                                                         &native, &diagnostic, diagnostic.count)
            } else {
                candidate = rb_create(core, rom, system.path, folder.path, &diagnostic, diagnostic.count)
            }
            guard let candidate else {
                throw SoftwareEmulationError.launchFailure(diagnostic: String(cString: diagnostic), platform: platform, native: native)
            }
            return candidate
        } prepare: { core in
            let compatibility: IPadCoreStateCompatibility?
            if let target = configuration.iPadCoreTarget {
                guard case .declared(let format, let capabilities) = core.metadata.nativeContract else {
                    throw SoftwareEmulationError.invalidBundledCoreManifest(platform)
                }
                compatibility = try IPadCoreStateCompatibility.verified(
                    platform: platform, target: target, buildID: configuration.coreBuildID,
                    format: format?.rawValue, capabilities: capabilities
                )
            } else {
                compatibility = nil
            }

            var battery = EmulationBattery(folder: folder, platform: platform)
            try battery.restore(into: core.handleOnWorker)
            return (battery: battery, compatibility: compatibility)
        }

        self.core = opened.core
        id = configuration.id
        self.folder = folder
        self.platform = platform
        battery = opened.preparation.battery
        quickSaveCompatibility = opened.preparation.compatibility
        quickSave = SoftwareQuickSaveStore(url: folder.appending(path: "Quick Save.plist"))
        configurationID = "\(configuration.contentID)/\(configuration.coreBuildID)/\(systemID)"
        rb_enable_software_frame_leases(handle)
        if platform == .nds { _ = rb_set_ds_host_clock(handle, true) }
        if supportsCheats, let stored = try? EmulationCheatList.read(EmulationCheat.self, from: cheatsURL) {
            do {
                try EmulationCheatList.applyEntries(stored, to: handle)
                cheats = stored
            } catch {
                _ = rb_clear_cheats(handle)
            }
        }
    }

    func close() { core.close() }

    func run(input: EmulationInput, performance: EmulationPerformance? = nil) throws(SoftwareEmulationError) {
        CoreFrameExecution.apply(input, to: handle)
        if let failure = CoreFrameExecution.run(handle, performance: performance) {
            throw .halted(failure)
        }
    }

    /// C lends these samples until the next operation. The producer consumes them synchronously.
    func deliverAudio(to audio: AudioOutput) -> Int {
        CoreFrameExecution.withAudioSamples(from: handle) { samples, frames in
            audio.enqueue(samples, frames: frames)
            return frames
        } ?? 0
    }

    func frame(force: Bool = false, allowBorrowedPreview: Bool = false) -> SoftwareEmulationWorker.Frame? {
        let raw = rb_frame(handle)
        // The previous game's framebuffer can survive restore and even the next duplicate video callback.
        guard restoredVideo?.bridgeSequence != raw.sequence else { return nil }
        restoredVideo = nil
        guard force || sequence != raw.sequence else { return nil }
        if let raster = SoftwareDisplayRaster(leasing: handle) {
            sequence = raw.sequence
            return .init(sessionID: id, sequence: raw.sequence, platform: platform, raster: raster,
                         preview: nil, copiedBytes: 0, stateRevision: stateRevision)
        }
        // When all leased slots are in use, keep running and keep the last presented picture.
        // A one-off state preview can still copy the newest borrowed frame.
        guard allowBorrowedPreview, let preview = RetroMedia.image(from: raw) else { return nil }
        sequence = raw.sequence
        return .init(sessionID: id, sequence: raw.sequence, platform: platform, raster: nil,
                     preview: preview, copiedBytes: preview.bytesPerRow * preview.height, stateRevision: stateRevision)
    }

    func writeState() throws {
        let bytes = try CoreSessionData.readState(from: handle)
        let raw = rb_frame(handle)
        let preview: Data?
        if let restoredVideo, restoredVideo.bridgeSequence == raw.sequence {
            preview = restoredVideo.preview
        } else {
            preview = RetroMedia.image(from: raw).flatMap(SoftwareQuickSaveStore.encodePreview)
        }
        try quickSave.write(bytes, preview: preview, configurationID: configurationID, compatibility: quickSaveCompatibility)
    }

    func readState() throws -> SoftwareEmulationWorker.Frame? {
        let save = try quickSave.read(configurationID: configurationID, compatibility: quickSaveCompatibility)
        let oldSequence = rb_frame(handle).sequence
        guard CoreSessionData.restoreState(save.state, to: handle) else {
            throw SoftwareEmulationError.loadFailed
        }
        stateRevision &+= 1
        let newSequence = rb_frame(handle).sequence
        let picture = save.preview.flatMap(SoftwareQuickSaveStore.decodePreview)
        if oldSequence == newSequence {
            restoredVideo = RestoredVideo(bridgeSequence: oldSequence, preview: picture == nil ? nil : save.preview)
        } else {
            restoredVideo = nil
        }
        if let picture {
            return .init(sessionID: id, sequence: newSequence, platform: platform, raster: nil,
                         preview: picture, copiedBytes: 0, stateRevision: stateRevision)
        }
        return frame(force: true, allowBorrowedPreview: true)
    }

    func addCheat(title: String, code: String) throws {
        guard let cleaned = EmulationCheatList.validatedCode(code, in: handle) else {
            throw SoftwareEmulationError.invalidCheat
        }
        guard cheats.count < 256 else { throw SoftwareEmulationError.tooManyCheats }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try updateCheats(cheats + [EmulationCheat(title: label, code: cleaned, enabled: true)])
    }

    func setCheat(id: UUID, enabled: Bool) throws {
        guard let index = cheats.firstIndex(where: { $0.id == id }) else { return }
        var updated = cheats
        updated[index].enabled = enabled
        try updateCheats(updated)
    }

    func removeCheat(id: UUID) throws {
        try updateCheats(cheats.filter { $0.id != id })
    }

    func checkpointBattery() -> BatterySaveStore.WriteFailure? {
        battery.checkpoint(handle)
    }

    private func updateCheats(_ updated: [EmulationCheat]) throws {
        guard supportsCheats else { throw SoftwareEmulationError.cheatsUnsupported }
        do {
            try EmulationCheatList.replace(updated, replacing: cheats, at: cheatsURL, in: handle)
        } catch is EmulationCheatList.ApplyError {
            throw SoftwareEmulationError.cheatApplicationFailed
        }
        cheats = updated
    }

    private static func prepareSystem(in folder: URL, platform: ROMPlatform, source: URL?) throws -> (URL, String) {
        let images: [DSSystemImages.Kind: Data]
        if platform == .nds, let source {
            let dumps = DSSystemImages(folder: source)
            images = dumps.isComplete ? try dumps.readAvailable() : [:]
        } else {
            images = [:]
        }

        let identity = images.isEmpty ? "built-in" : DSWorkingImages.fingerprint(images, includingFilenames: false)
        let system = folder.appending(path: "System/\(identity)", directoryHint: .isDirectory)
        try DSWorkingImages.seed(images, at: system, existingImages: .preserve)
        return (system, identity)
    }
}

import CoreGraphics
import Foundation
import RetroBridge
import StudioCoreSupport

/// Adapts the shared core session to desktop peripherals and presentation.
final class MacCoreSession: Sendable {
    struct OpenError: LocalizedError {
        let diagnostic: String
        var errorDescription: String? { diagnostic }
    }

    struct Metadata: Sendable {
        private let core: EmulationCoreSession.Metadata
        let microphoneRate: UInt32
        let supportsThreeDSCamera: Bool
        let supportsThreeDSMotion: Bool
        let supportsThreeDSStereo: Bool
        let supportsGameBoyPrinter: Bool
        private let readers = ReaderSupport()

        var libraryVersion: String? { core.libraryVersion }
        var framesPerSecond: Double { core.framesPerSecond }
        var sampleRate: Double { core.sampleRate }
        var supportsSnapshots: Bool { core.supportsSnapshots }
        var supportsCheats: Bool { core.supportsCheats }
        var nativeCoreContract: CoreArtifactProvenance.NativeContract { core.nativeContract }
        var eReaderPlayers: [Int] { readers.supportedPlayers }

        func pendingEReaderCards(player: Int) -> Int { readers.pendingCards(player: player) }

        fileprivate init(core: EmulationCoreSession.Metadata, session: OpaquePointer) {
            self.core = core
            microphoneRate = rb_microphone_rate(session)
            supportsThreeDSCamera = rb_3ds_camera_supported(session)
            supportsThreeDSMotion = rb_3ds_motion_supported(session)
            supportsThreeDSStereo = rb_3ds_stereo_supported(session)
            supportsGameBoyPrinter = rb_game_boy_printer_supported(session)
            refreshReaders(in: session)
        }

        // The standalone e-Reader core completes cartridge setup on its first frame.
        fileprivate func refreshReaders(in session: OpaquePointer) {
            readers.refresh(in: session)
        }
    }

    private final class ReaderSupport: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = (first: -1, second: -1)

        var supportedPlayers: [Int] {
            let counts = lock.withLock { pending }
            return [counts.first, counts.second].enumerated().compactMap { $0.element >= 0 ? $0.offset : nil }
        }

        func pendingCards(player: Int) -> Int {
            let counts = lock.withLock { pending }
            switch player {
            case 0: return counts.first
            case 1: return counts.second
            default: return -1
            }
        }

        func refresh(in session: OpaquePointer) {
            let first = Int(rb_ereader_pending(session, 0))
            let second = Int(rb_ereader_pending(session, 1))
            lock.withLock { pending = (first, second) }
        }
    }

    struct Frame: Sendable {
        let picture: CPUFrame
        let pixels: Data
        let sequence: UInt64

        var image: CGImage { picture.full }
    }

    enum DisplayMode: Sendable {
        case raster, softwareMetal, nativeMetal, openGLMetal
    }

    enum DisplayFrame: Sendable {
        case raster(Frame)
        case openGLFallback(Frame)
        case software(SoftwareDisplayRaster)
        case metal(MacMetalFrame)

        var sequence: UInt64 {
            switch self {
            case .raster(let frame), .openGLFallback(let frame): frame.sequence
            case .software(let raster): raster.sequence
            case .metal(let frame): frame.sequence
            }
        }
    }

    struct PrinterStrip: Sendable {
        let rows: Data
        let top: Int
        let bottom: Int
    }

    let id = UUID()
    let metadata: Metadata
    let screenLayout: CPUFrame.Layout
    private let core: EmulationCoreSession

    private init(core: EmulationCoreSession, metadata: Metadata, screenLayout: CPUFrame.Layout) {
        self.core = core
        self.metadata = metadata
        self.screenLayout = screenLayout
    }

    static func open(screenLayout: CPUFrame.Layout = .single,
                     _ load: @escaping @Sendable (inout [CChar]) throws -> OpaquePointer?) throws -> MacCoreSession {
        let opened = try EmulationCoreSession.open {
            var error = [CChar](repeating: 0, count: 1024)
            guard let session = try load(&error) else {
                throw OpenError(diagnostic: String(cString: error))
            }
            return session
        } prepare: { core in
            core.access { Metadata(core: core.metadata, session: $0) }
        }
        return MacCoreSession(core: opened.core, metadata: opened.preparation, screenLayout: screenLayout)
    }

    /// Run an explicit core command. Any borrowed buffer must be copied in the closure.
    func access<Value: Sendable>(_ operation: @escaping @Sendable (OpaquePointer) -> Value) -> Value {
        core.access { [metadata] session in
            defer { metadata.refreshReaders(in: session) }
            return operation(session)
        }
    }

    func access<Value: Sendable>(_ operation: @escaping @Sendable (OpaquePointer) throws -> Value) throws -> Value {
        let result = access { session in Result { try operation(session) } }
        return try result.get()
    }

    /// Enqueue frame work. Closing drains preceding work and ignores any later submission.
    func perform(_ operation: @escaping @Sendable (OpaquePointer) -> Void) {
        core.perform { [metadata] session in
            operation(session)
            metadata.refreshReaders(in: session)
        }
    }

    func withOpenHandleOnWorker(_ operation: (OpaquePointer) -> Void) -> Bool {
        core.withOpenHandleOnWorker { session in
            defer { metadata.refreshReaders(in: session) }
            operation(session)
        }
    }

    /// A foreground caller can await a FIFO command without waiting on the main thread.
    /// Resolve the continuation even if a preceding command has closed this allocation.
    func command<Value: Sendable>(_ operation: @escaping @Sendable (OpaquePointer) throws -> Value) async throws -> Value {
        try await core.command { [metadata] session in
            defer { metadata.refreshReaders(in: session) }
            return try operation(session)
        }
    }

    func close() { core.close() }

    typealias CloseCompletion = EmulationCoreSession.CloseCompletion

    func enqueueClose(then cleanup: @escaping @Sendable () -> Void = {}) -> CloseCompletion {
        core.enqueueClose(then: cleanup)
    }

    func closeInBackground() async {
        await enqueueClose().waitInBackground()
    }

    static func resetGuest(_ core: OpaquePointer, cheats: [GameCheat]?) -> String? {
        rb_reset(core)
        if let cheats {
            do { try MacCheatTransaction.apply(cheats, to: core) }
            catch { return RuntimeAlerts.message(for: error) }
        }
        return nil
    }

    /// Copy the current picture before another core call can replace its backing storage.
    static func copyFrame(from session: OpaquePointer, after sequence: UInt64? = nil,
                          layout: CPUFrame.Layout = .single,
                          performance: EmulationPerformance? = nil) -> Frame? {
        guard rb_frame_sequence(session) != sequence else { return nil }
        let raw = rb_frame(session)
        let start = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
        guard let raster = RetroMedia.raster(from: raw) else { return nil }
        let picture = CPUFrame(raster.image, layout: layout)
        if let start {
            performance?.record(.presentationCopy, since: start)
            performance?.notePresentationCopy(bytes: raster.pixels.count)
        }
        return Frame(picture: picture, pixels: raster.pixels, sequence: raw.sequence)
    }

    func displayFrame(from session: OpaquePointer, after sequence: UInt64?, mode: DisplayMode,
                      performance: EmulationPerformance?) -> DisplayFrame? {
        switch mode {
        case .raster:
            break
        case .softwareMetal:
            guard let raster = SoftwareDisplayRaster(leasing: session), raster.sequence != sequence else { return nil }
            return .software(raster)
        case .nativeMetal:
            let shared = rb_acquire_metal_frame(session)
            if let frame = MacMetalFrame(shared, performance: performance), frame.screenBounds != nil {
                return frame.sequence == sequence ? nil : .metal(frame)
            }
        case .openGLMetal:
            let shared = rb_acquire_opengl_metal_frame(session)
            if let lease = shared.lease {
                guard shared.sequence != sequence else {
                    rb_release_opengl_metal_frame(lease)
                    return nil
                }
                if let frame = MacMetalFrame(shared, performance: performance) { return .metal(frame) }
                _ = rb_set_opengl_metal_delivery(session, false)
            } else if rb_opengl_metal_delivery_enabled(session) {
                // A busy or incomplete surface does not justify a synchronous pixel readback.
                return nil
            }
            // Publish the fallback even if its sequence matches the frame currently shown in Metal.
            return Self.copyFrame(from: session, layout: screenLayout, performance: performance).map(DisplayFrame.openGLFallback)
        }
        return Self.copyFrame(from: session, after: sequence, layout: screenLayout, performance: performance)
            .map(DisplayFrame.raster)
    }

    static func copyAudio(from session: OpaquePointer) -> [Int16] {
        CoreFrameExecution.withAudioSamples(from: session) { samples, frames in
            Array(UnsafeBufferPointer(start: samples, count: frames * 2))
        } ?? []
    }

    static func captureRewindCheckpoint(from session: OpaquePointer) -> RewindHistory.Checkpoint? {
        guard let state = try? CoreSessionData.readState(from: session) else { return nil }
        return RewindHistory.Checkpoint(state: state)
    }

    static func drainPrinter(from session: OpaquePointer) -> [PrinterStrip] {
        var strips: [PrinterStrip] = []
        while true {
            let strip = rb_game_boy_printer_strip(session)
            guard let pixels = strip.pixels else { return strips }
            if strip.width == 160 {
                strips.append(PrinterStrip(rows: Data(bytes: pixels, count: Int(strip.width) * Int(strip.height)),
                                           top: Int(strip.topMargin), bottom: Int(strip.bottomMargin)))
            }
            rb_consume_game_boy_printer_strip(session)
        }
    }
}

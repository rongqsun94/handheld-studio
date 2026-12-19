import Combine
import CoreGraphics
import Foundation
import RetroBridge
import StudioCoreSupport

/// Publishes the visible frame and owns the desktop renderer's mode and frame sequence.
@MainActor
final class MacVideoPresentation: ObservableObject {
    enum MetalDelivery: Sendable {
        case openGL, vulkan, softwareAnaglyph

        nonisolated func setEnabled(_ enabled: Bool, in core: OpaquePointer) -> Bool {
            switch self {
            case .openGL: rb_set_opengl_metal_delivery(core, enabled)
            case .vulkan: rb_set_vulkan_metal_delivery(core, enabled)
            case .softwareAnaglyph: rb_set_software_3ds_anaglyph_atlas(core, enabled)
            }
        }
    }

    @Published private(set) var frame: VideoFrame?
    @Published private(set) var metalFrame: MacMetalFrame?
    @Published private(set) var directMetalEnabled = false
    private(set) var softwareMetalEnabled = false
    private(set) var sequence: UInt64?
    private(set) var performance: EmulationPerformance?
    var didFallBackToRaster: (() -> Void)?

    private var platform: Platform?

    var activeMetalDelivery: MetalDelivery? {
        if directMetalEnabled { return platform == .ds ? .openGL : .vulkan }
        if softwareMetalEnabled, platform == .threeDS { return .softwareAnaglyph }
        return nil
    }

    func begin(platform: Platform, performance: EmulationPerformance?,
               directMetal: Bool, softwareMetal: Bool) {
        self.platform = platform
        self.performance = performance
        sequence = nil
        softwareMetalEnabled = softwareMetal
        directMetalEnabled = directMetal
    }

    func end() {
        frame = nil
        metalFrame = nil
        performance = nil
        softwareMetalEnabled = false
        directMetalEnabled = false
        platform = nil
    }

    func updateDirectMetal(_ enabled: Bool) {
        directMetalEnabled = enabled
    }

    func displayMode(requiresRaster: Bool) -> MacCoreSession.DisplayMode {
        guard !requiresRaster else { return .raster }
        if softwareMetalEnabled { return .softwareMetal }
        guard directMetalEnabled else { return .raster }
        return platform == .ds ? .openGLMetal : .nativeMetal
    }

    func sequence(for mode: MacCoreSession.DisplayMode) -> UInt64? {
        switch mode {
        case .raster:
            return metalFrame != nil || frame?.softwareRaster != nil ? nil : sequence
        case .softwareMetal:
            return frame?.softwareRaster == nil ? nil : sequence
        case .nativeMetal, .openGLMetal:
            return sequence
        }
    }

    func present(_ frame: MacCoreSession.DisplayFrame) {
        switch frame {
        case .raster(let raster):
            sequence = raster.sequence
            presentRaster(raster.picture, pixels: raster.pixels)
        case .openGLFallback(let raster):
            directMetalEnabled = false
            sequence = raster.sequence
            presentRaster(raster.picture, pixels: raster.pixels)
            didFallBackToRaster?()
        case .software(let raster):
            guard softwareMetalEnabled else { return }
            sequence = raster.sequence
            self.frame = VideoFrame(software: raster, platform: platform, performance: performance)
        case .metal(let metal):
            guard directMetalEnabled else { return }
            if metal.isOpenGL, let sequence, metal.sequence <= sequence { return }
            sequence = metal.sequence
            metalFrame = metal
        }
    }

    func presentRaster(_ picture: CPUFrame, pixels: Data? = nil) {
        if metalFrame != nil { metalFrame = nil }
        frame = VideoFrame(picture, pixels: pixels)
    }

    func presentReplayPicture(_ picture: VideoFrame?) {
        sequence = nil
        metalFrame = nil
        frame = picture
    }

    func frameForCapture() -> MacPresentedFrame? {
        if let metalFrame { return .metal(metalFrame) }
        return softwareFrameForCapture()
    }

    func softwareFrameForCapture() -> MacPresentedFrame? {
        if let raster = frame?.softwareRaster { return .software(raster, performance) }
        return frame?.full.map(MacPresentedFrame.image)
    }

    func disableSoftwareMetal(in session: MacCoreSession?) {
        guard softwareMetalEnabled else { return }
        if let delivery = activeMetalDelivery, delivery == .softwareAnaglyph {
            session?.perform { _ = delivery.setEnabled(false, in: $0) }
        }
        softwareMetalEnabled = false
        if let visible = frame, let raster = visible.softwareRaster {
            let layout = session?.screenLayout ?? .single
            let performance = self.performance
            Task { [weak self] in
                let fallback = await Task.detached(priority: .userInitiated) {
                    MacPresentedFrame.copySoftware(raster, performance: performance).map {
                        (picture: CPUFrame($0.image, layout: layout), pixels: $0.pixels)
                    }
                }.value
                // A newer raster or a different game can reach the view during the conversion.
                guard let self, !self.softwareMetalEnabled, self.frame === visible else { return }
                if let fallback { presentRaster(fallback.picture, pixels: fallback.pixels) }
                else { frame = nil }
            }
        }
        didFallBackToRaster?()
    }

    func disableDirectMetal(in session: MacCoreSession, paused: Bool,
                            isSessionCurrent: @escaping @MainActor @Sendable () -> Bool) {
        guard directMetalEnabled else { return }
        let visibleFrame = metalFrame
        let pausedFrame = paused ? visibleFrame : nil
        let delivery: MetalDelivery = platform == .ds ? .openGL : .vulkan
        directMetalEnabled = false
        didFallBackToRaster?()
        let performance = self.performance
        let layout = session.screenLayout
        session.perform { [weak self] core in
            _ = delivery.setEnabled(false, in: core)
            guard visibleFrame != nil else { return }
            let fallback = pausedFrame?.copyRaster(from: core, layout: layout)
                ?? MacCoreSession.copyFrame(from: core, layout: layout, performance: performance)
            Task { @MainActor in
                guard let self, !self.directMetalEnabled, isSessionCurrent(), let metal = self.metalFrame else { return }
                if let fallback {
                    if metal.sequence <= fallback.sequence { self.present(.raster(fallback)) }
                } else {
                    self.metalFrame = nil
                }
            }
        }
    }
}

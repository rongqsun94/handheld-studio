#if os(iOS) || os(macOS)
#if os(macOS)
import AppKit
#endif
import MetalKit
import SwiftUI

/// Presents one software raster as one or more cropped screens without a CGImage conversion.
@MainActor
public struct SoftwareMetalDisplay {
    public static var isAvailable: Bool { MetalGamePipeline.shared != nil }

    private let raster: SoftwareDisplayRaster
    private let screens: [MetalGameScreen]
    private let size: CGSize
    private let filter: DisplayFilter
    private let performance: EmulationPerformance?
    private let onFailure: @MainActor () -> Void

    public init(raster: SoftwareDisplayRaster, screens: [MetalGameScreen], size: CGSize, filter: DisplayFilter = .sharp,
                performance: EmulationPerformance? = nil,
                onFailure: @escaping @MainActor () -> Void) {
        self.raster = raster
        self.screens = screens
        self.size = size
        self.filter = filter
        self.performance = performance
        self.onFailure = onFailure
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(pipeline: MetalGamePipeline.shared)
    }

    private func makeView(coordinator: Coordinator) -> MTKView {
        #if os(macOS)
        let view = NoninteractiveMetalView(frame: .zero, device: MetalGamePipeline.shared?.device)
        #else
        let view = MTKView(frame: .zero, device: MetalGamePipeline.shared?.device)
        #endif
        view.colorPixelFormat = MetalGamePipeline.destinationFormat
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        #if os(macOS)
        view.layer?.isOpaque = false
        #else
        view.isOpaque = false
        view.layer.isOpaque = false
        view.isUserInteractionEnabled = false
        #endif
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = coordinator
        return view
    }

    @MainActor
    public final class Coordinator: NSObject, MTKViewDelegate {
        private struct Slot {
            var texture: MTLTexture?
            var isFree = true
        }

        private let pipeline: MetalGamePipeline?
        private var slots = [Slot(), Slot(), Slot()]
        private var frame: SoftwareMetalDisplay?
        private var needsRetry = false
        private var failed = false

        fileprivate init(pipeline: MetalGamePipeline?) {
            self.pipeline = pipeline
        }

        fileprivate func update(_ frame: SoftwareMetalDisplay, view: MTKView) {
            self.frame = frame
            if pipeline == nil {
                reportFailure()
            } else {
                view.requestSoftwareDraw()
            }
        }

        public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.requestSoftwareDraw()
        }

        public func draw(in view: MTKView) {
            guard let frame, let pipeline, !failed else { return }
            guard let index = slots.firstIndex(where: \.isFree) else {
                // Draw the latest frame as soon as the GPU frees a texture.
                needsRetry = true
                return
            }
            needsRetry = false
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let raster = frame.raster
            if slots[index].texture?.width != raster.width || slots[index].texture?.height != raster.height {
                slots[index].texture = pipeline.sourceTexture(width: raster.width, height: raster.height)
            }
            guard let texture = slots[index].texture, let submission = pipeline.queue.makeCommandBuffer() else {
                reportFailure()
                return
            }
            let performance = frame.performance
            let uploadStart = performance.map { _ in DispatchTime.now().uptimeNanoseconds }
            guard pipeline.upload(raster.pixels, stride: raster.stride, to: texture) else {
                reportFailure()
                return
            }
            if let uploadStart {
                performance?.noteSoftwareTextureUpload(bytes: raster.stride * raster.height, since: uploadStart)
            }
            guard pipeline.encode(source: texture, screens: frame.screens, logicalSize: frame.size,
                                  filter: frame.filter, pass: pass, submission: submission) else {
                reportFailure()
                return
            }

            slots[index].isFree = false
            submission.present(drawable)
            submission.addCompletedHandler { [weak self, weak view] result in
                let completed = result.status == .completed
                if completed { performance?.noteSoftwareMetalPresentation() }
                Task { @MainActor [weak self, weak view] in
                    guard let self else { return }
                    self.slots[index].isFree = true
                    if !completed {
                        self.reportFailure()
                    } else if self.needsRetry {
                        self.needsRetry = false
                        view?.requestSoftwareDraw()
                    }
                }
            }
            submission.commit()
        }

        private func reportFailure() {
            guard !failed else { return }
            failed = true
            Task { @MainActor [weak self] in self?.frame?.onFailure() }
        }
    }
}

#if os(macOS)
extension SoftwareMetalDisplay: NSViewRepresentable {
    public func makeNSView(context: Context) -> MTKView {
        makeView(coordinator: context.coordinator)
    }

    public func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(self, view: view)
    }
}

private final class NoninteractiveMetalView: MTKView {
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#else
extension SoftwareMetalDisplay: UIViewRepresentable {
    public func makeUIView(context: Context) -> MTKView {
        makeView(coordinator: context.coordinator)
    }

    public func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.update(self, view: view)
    }
}
#endif

private extension MTKView {
    func requestSoftwareDraw() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }
}
#endif

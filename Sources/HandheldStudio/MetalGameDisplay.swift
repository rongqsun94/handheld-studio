import MetalKit
import StudioCoreSupport
import SwiftUI

enum ThreeDSPresentationPreference {
    case automatic
    case raster

    static var processDefault: Self {
        Self(environmentValue: ProcessInfo.processInfo.environment["HANDHELD_METAL_DISPLAY"])
    }

    init(environmentValue: String?) {
        self = environmentValue == "0" ? .raster : .automatic
    }

    func allowsSharedMetal(useVulkan: Bool, scale: Int, pipelineAvailable: @autoclosure () -> Bool) -> Bool {
        self == .automatic && useVulkan && (2...3).contains(scale) && pipelineAvailable()
    }
}

@MainActor
struct MetalGameDisplay: NSViewRepresentable {
    enum Source {
        case raster(CGImage, Data)
        case shared(MacMetalFrame)
    }

    private static var pipeline: MetalGamePipeline? { MetalGamePipeline.shared }
    static var isAvailable: Bool { pipeline != nil }

    let source: Source
    let screens: [MetalGameScreen]
    let size: CGSize
    let filter: DisplayFilter
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(pipeline: Self.pipeline) }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: Self.pipeline?.device)
        view.colorPixelFormat = MetalGamePipeline.destinationFormat
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.layer?.isOpaque = false
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.update(self, view: view)
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private struct Slot {
            var texture: MTLTexture?
            var submission: MTLCommandBuffer?
        }

        private let pipeline: MetalGamePipeline?
        private var slots = [Slot(), Slot(), Slot()]
        private var pendingSubmissions: [MTLCommandBuffer] = []
        private var frame: MetalGameDisplay?
        private var retryScheduled = false
        private var failed = false

        init(pipeline: MetalGamePipeline?) { self.pipeline = pipeline }

        fileprivate func update(_ frame: MetalGameDisplay, view: MTKView) {
            self.frame = frame
            view.needsDisplay = true
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.needsDisplay = true
        }

        func draw(in view: MTKView) {
            guard let frame, !failed else { return }
            guard let pipeline else { return reportFailure() }
            pendingSubmissions.removeAll { $0.status == .completed || $0.status == .error }
            guard pendingSubmissions.count < slots.count else {
                retry(in: view)
                return
            }
            if case .shared(let shared) = frame.source {
                drawShared(shared, frame: frame, pipeline: pipeline, view: view)
            } else if case .raster(let image, let pixels) = frame.source {
                drawRaster(image, pixels: pixels, frame: frame, pipeline: pipeline, view: view)
            }
        }

        private func drawShared(_ shared: MacMetalFrame, frame: MetalGameDisplay, pipeline: MetalGamePipeline, view: MTKView) {
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            guard shared.texture.device.registryID == pipeline.device.registryID,
                  let submission = pipeline.queue.makeCommandBuffer() else { return reportFailure() }
            shared.waitForProducer(on: submission)
            guard pipeline.encode(source: shared.texture, screens: frame.screens, logicalSize: frame.size,
                                  filter: frame.filter, pass: pass, submission: submission,
                                  bottomLeftOrigin: shared.bottomLeftOrigin) else { return reportFailure() }
            commit(submission, drawable: drawable, retaining: shared)
        }

        private func drawRaster(_ image: CGImage, pixels: Data, frame: MetalGameDisplay,
                                pipeline: MetalGamePipeline, view: MTKView) {
            guard let index = slots.firstIndex(where: {
                guard let status = $0.submission?.status else { return true }
                return status == .completed || status == .error
            }) else {
                retry(in: view)
                return
            }
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
            let width = image.width
            let height = image.height
            if slots[index].texture?.width != width || slots[index].texture?.height != height {
                slots[index].texture = pipeline.sourceTexture(width: width, height: height)
            }
            guard let texture = slots[index].texture, let submission = pipeline.queue.makeCommandBuffer(),
                  pipeline.upload(pixels, stride: image.bytesPerRow, to: texture),
                  pipeline.encode(source: texture, screens: frame.screens, logicalSize: frame.size,
                                  filter: frame.filter, pass: pass, submission: submission)
            else { return reportFailure() }

            slots[index].submission = submission
            commit(submission, drawable: drawable, retaining: nil)
        }

        private func commit(_ submission: MTLCommandBuffer, drawable: CAMetalDrawable, retaining shared: MacMetalFrame?) {
            pendingSubmissions.append(submission)
            submission.present(drawable)
            submission.addCompletedHandler { [weak self] result in
                if result.status == .completed { shared?.notePresentation() }
                else { Task { @MainActor in self?.reportFailure() } }
                // Do not return the producer's slot before Metal has finished sampling it.
                withExtendedLifetime(shared) {}
            }
            submission.commit()
        }

        private func reportFailure() {
            guard !failed else { return }
            failed = true
            Task { @MainActor [weak self] in self?.frame?.onFailure() }
        }

        private func retry(in view: MTKView) {
            guard !retryScheduled else { return }
            retryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self, weak view] in
                self?.retryScheduled = false
                view?.needsDisplay = true
            }
        }
    }
}

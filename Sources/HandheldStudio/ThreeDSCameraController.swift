import Combine
import Foundation
import RetroBridge

@MainActor
final class ThreeDSCameraController: ObservableObject {
    typealias GuestWriter = @MainActor (Data?, MacFrameWorker.Cancellation, MacFrameWorker.Cancellation?) async throws -> Void

    @Published private(set) var image: ThreeDSCameraImage?
    @Published private(set) var isStarting = false
    @Published private(set) var isActive = false
    @Published private(set) var error: String?
    let preview = ThreeDSCameraPreview()

    var activeCaptureID: UUID? { isActive && guestUpdate == nil ? capture?.id : nil }

    private struct Capture {
        let id = UUID()
        let source: any ThreeDSLiveCamera
        let startup = MacFrameWorker.Cancellation()
        var clearIssued = false
    }

    private enum StopFrame {
        case blank, previousImage
    }

    private let uptime: () -> TimeInterval
    private var capture: Capture?
    private var lastFrameAt: TimeInterval = 0
    private var imageRequest: UUID?
    private var guestLifetime = MacFrameWorker.Cancellation()
    private var guestUpdate: (id: UUID, task: Task<Void, any Error>)?

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    func setImageInBackground(prepare: @escaping @Sendable () throws -> ThreeDSCameraImage?,
                              sessionIsCurrent: @escaping @MainActor () -> Bool,
                              updateGuest: @escaping GuestWriter) async throws {
        let request = UUID()
        imageRequest = request
        defer { if imageRequest == request { imageRequest = nil } }
        let prepared = await Task.detached(priority: .userInitiated, operation: prepare).result
        try Task.checkCancellation()
        guard imageRequest == request, sessionIsCurrent() else { throw CancellationError() }
        let image = try prepared.get()
        try await performGuestUpdate { lifetime in
            guard self.imageRequest == request, sessionIsCurrent() else { throw CancellationError() }
            let previousCapture = self.capture?.id
            try await updateGuest(image?.pixels, lifetime, nil)
            guard !lifetime.isCancelled, sessionIsCurrent() else { throw CancellationError() }
            self.didSetImage(image, replacingCapture: previousCapture)
        }
    }

    func start(_ source: (any ThreeDSLiveCamera)? = nil, sessionIsCurrent: @escaping @MainActor () -> Bool,
               updateGuest: @escaping GuestWriter) async throws {
        guard capture == nil, sessionIsCurrent() else { return }
        imageRequest = nil
        let opening = Capture(source: source ?? MacThreeDSLiveCamera())
        capture = opening
        error = nil
        isStarting = true
        do {
            try await opening.source.start()
            guard validateCapture(opening.id, sessionIsCurrent: sessionIsCurrent) else { return }
            try Task.checkCancellation()
            capture?.clearIssued = true
            try await performGuestUpdate { lifetime in
                guard self.validateCapture(opening.id, sessionIsCurrent: sessionIsCurrent) else { return }
                try await updateGuest(nil, lifetime, opening.startup)
                guard !lifetime.isCancelled, self.validateCapture(opening.id, sessionIsCurrent: sessionIsCurrent) else { return }
                self.image = nil
                self.lastFrameAt = self.uptime()
                self.isActive = true
                self.isStarting = false
            }
        } catch {
            guard validateCapture(opening.id, sessionIsCurrent: sessionIsCurrent) else { return }
            cancelCapture()
            throw error
        }
    }

    /// Cancel host capture immediately during retirement or when a frame fails.
    func abandonLiveCapture(restoreGuest: (Data?) -> Void) {
        guard let frame = stopCapture() else { return }
        invalidateGuestUpdates()
        restoreGuest(pixels(for: frame))
        if frame == .blank { image = nil }
    }

    func stopInBackground(sessionIsCurrent: @escaping @MainActor () -> Bool,
                          updateGuest: @escaping GuestWriter) async throws {
        guard let frame = stopCapture() else { return }
        try await performGuestUpdate { lifetime in
            guard sessionIsCurrent() else { throw CancellationError() }
            try await updateGuest(self.pixels(for: frame), lifetime, nil)
            guard !lifetime.isCancelled, sessionIsCurrent() else { throw CancellationError() }
            if frame == .blank { self.image = nil }
        }
    }

    func reset() {
        invalidateGuestUpdates()
        cancelCapture()
        image = nil
        error = nil
    }

    /// Polls the host camera without touching the guest. Preview waits for the guest to accept the frame.
    func nextFrame() throws -> ThreeDSCameraFrame? {
        guard isActive, let capture else { return nil }
        let now = uptime()
        if let frame = try capture.source.takeFrame() {
            lastFrameAt = now
            return frame
        }
        if now - lastFrameAt > 5 {
            throw StudioError("Mac 相机未传来画面。可以在相机面板中重新开启。")
        }
        return nil
    }

    func didPresent(_ frame: ThreeDSCameraFrame, captureID: UUID) {
        guard activeCaptureID == captureID else { return }
        preview.image = frame.preview
    }

    func reportFailure(_ error: any Error, clearGuest: () -> Void) {
        abandonLiveCapture { _ in clearGuest() }
        self.error = error.localizedDescription
    }

    nonisolated static func writeGuestFrame(_ pixels: Data?, to core: OpaquePointer) -> Bool {
        guard let pixels else { return rb_set_3ds_camera_frame(core, nil, 0, 0, 0) }
        return pixels.withUnsafeBytes { bytes in
            rb_set_3ds_camera_frame(core, bytes.bindMemory(to: UInt8.self).baseAddress,
                                   UInt32(ThreeDSCameraImage.width), UInt32(ThreeDSCameraImage.height),
                                   ThreeDSCameraImage.stride)
        }
    }

    private func validateCapture(_ id: UUID, sessionIsCurrent: () -> Bool) -> Bool {
        guard capture?.id == id else { return false }
        guard sessionIsCurrent() else {
            cancelCapture()
            return false
        }
        return true
    }

    private func didSetImage(_ image: ThreeDSCameraImage?, replacingCapture id: UUID?) {
        if capture?.id == id { cancelCapture() }
        error = nil
        self.image = image
    }

    private func stopCapture() -> StopFrame? {
        imageRequest = nil
        let frame: StopFrame? = isActive ? .blank : capture?.clearIssued == true ? .previousImage : nil
        cancelCapture()
        return frame
    }

    private func pixels(for frame: StopFrame) -> Data? {
        switch frame {
        case .blank: nil
        case .previousImage: image?.pixels
        }
    }

    /// Finish a submitted guest write before publishing or applying the next camera change.
    private func performGuestUpdate(_ action: @escaping @MainActor (MacFrameWorker.Cancellation) async throws -> Void) async throws {
        let id = UUID()
        let previous = guestUpdate?.task
        let lifetime = guestLifetime
        let task = Task { @MainActor in
            if let previous { _ = await previous.result }
            guard !lifetime.isCancelled else { throw CancellationError() }
            try await action(lifetime)
        }
        guestUpdate = (id, task)
        defer { if guestUpdate?.id == id { guestUpdate = nil } }
        try await task.value
    }

    private func invalidateGuestUpdates() {
        imageRequest = nil
        guestLifetime.cancel()
        guestLifetime = MacFrameWorker.Cancellation()
        guestUpdate = nil
    }

    private func cancelCapture() {
        guard let capture else { return }
        self.capture = nil
        capture.startup.cancel()
        capture.source.stop()
        isStarting = false
        isActive = false
        preview.image = nil
    }
}

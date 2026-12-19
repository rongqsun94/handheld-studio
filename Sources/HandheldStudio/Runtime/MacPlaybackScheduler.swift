import Combine
import Foundation
import StudioCoreSupport

/// Owns the admission and delivery of frame work for the current desktop core.
@MainActor
final class MacPlaybackScheduler: ObservableObject {
    struct ForwardOptions {
        let controls: MacInputRouter.Snapshot
        let speed: Int
        let canChangeSpeed: Bool
        let followsReplay: Bool
        let needsWorker: Bool
        let supportsRewind: Bool
        let muted: Bool
        let rewindInterval: Int?
        let displayMode: MacCoreSession.DisplayMode

        var multiplier: Int {
            !followsReplay && canChangeSpeed && controls.fastForwardHeld ? max(2, speed) : speed
        }
    }

    enum ManualFrame {
        case pausedStep, cameraPreview
        case forward(MacInputRouter.Snapshot, count: Int)
    }

    struct CameraUpload {
        let captureID: UUID
        let frame: ThreeDSCameraFrame
    }

    struct Presentation {
        let records: Bool
        let usesPeripherals: Bool
        let stepping: Bool
        let camera: CameraUpload?
        let replayInput: InputReplay.Frame?
        let cancellation: MacFrameWorker.Cancellation?
        let presentationEpoch: UInt64
    }

    enum Delivery {
        case playback(MacFrameWorker.PlaybackDelivery, Presentation)
        case rewind(MacFrameWorker.RewindDelivery)
    }

    private enum PendingFrame {
        case playback(Presentation)
        case rewind(MacFrameWorker.RewindRequest, held: Bool)
    }

    private enum Step {
        case requested(MacInputRouter.Snapshot)
        case submitted
    }

    @Published private var step: Step?
    private let rewind = MacRewindController()
    private var rewindObservation: AnyCancellable?
    private weak var audio: AudioOutput?
    private var clock: MacFrameClock?
    private var worker: MacFrameWorker?
    private var pending: PendingFrame?
    private var pollTimer: Timer?
    private var completedOutsideClock: UInt64 = 0
    private(set) var guestFrames = 0
    private var sampledFrame = 0
    private var sampledAt = Date()
    private var previousManualFrame: UInt64?
    private var previousPoll: UInt64?
    private(set) var isPlayingContinuously = false

    var clockReady: (() -> Void)?
    var workerReady: (() -> Void)?
    var poll: (() -> Void)?

    var completedCoreFrames: UInt64 { completedOutsideClock + (clock?.completedFrames ?? 0) }
    var hasContinuousFrameInFlight: Bool { clock?.hasFrameInFlight == true }
    var hasPendingFrame: Bool { pending != nil }
    var stepInProgress: Bool { step != nil }
    var isRewinding: Bool { rewind.isHeld }
    var rewindStepInProgress: Bool { rewind.stepInProgress }
    var historyAvailable: Bool { rewind.historyAvailable }

    init() {
        rewindObservation = rewind.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var requestedStep: MacInputRouter.Snapshot? {
        if case .requested(let controls) = step { return controls }
        return nil
    }

    var stepSubmitted: Bool {
        if case .submitted = step { return true }
        return false
    }

    var hasPendingRewind: Bool {
        if case .rewind = pending { return true }
        return false
    }

    var pendingPresentation: Presentation? {
        if case .playback(let presentation) = pending { return presentation }
        return nil
    }

    func resetTiming() {
        completedOutsideClock = 0
        guestFrames = 0
        sampledFrame = 0
        sampledAt = .now
        previousManualFrame = nil
        previousPoll = nil
    }

    func attach(to session: MacCoreSession, audio: AudioOutput, performance: EmulationPerformance?) {
        self.audio = audio
        clock = MacFrameClock(session: session, fps: session.metadata.framesPerSecond, audio: audio,
                              performance: performance) { [weak self] id in
            Task { @MainActor in
                guard let self, self.clock?.id == id else { return }
                self.clockReady?()
            }
        }
        worker = MacFrameWorker(session: session, performance: performance) { [weak self] id in
            Task { @MainActor in
                guard let self, self.worker?.id == id else { return }
                self.workerReady?()
            }
        }
    }

    func detach() {
        completedOutsideClock += clock?.completedFrames ?? 0
        clock = nil
        worker = nil
        audio = nil
    }

    func startPolling(at framesPerSecond: Double) {
        let timer = Timer(timeInterval: 1 / max(1, framesPerSecond), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll?() }
        }
        timer.tolerance = 0.001
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    @discardableResult
    func startContinuousIfEligible(_ options: ForwardOptions, clearingAudio: Bool = false) -> Bool {
        guard let clock, !options.needsWorker, !options.followsReplay, !hasPendingFrame, !rewind.hasRequestedStep,
              !rewind.isHeld, !(options.supportsRewind && options.controls.rewindHeld) else { return false }
        clock.submit(.init(controls: options.controls, multiplier: options.multiplier, muted: options.muted,
                           rewindInterval: options.rewindInterval, displayMode: options.displayMode),
                     clearingAudio: clearingAudio)
        isPlayingContinuously = true
        previousManualFrame = nil
        return true
    }

    /// Selects the next core job after accepted work has been delivered. Rewind owns the
    /// clock until its restore completes; other work can still update playback counters.
    func advanceOnPoll(paused: Bool, supportsRewind: Bool, liveCamera: Bool,
                       forward: () -> ForwardOptions, prepareRewind: () -> Void,
                       manual: (ManualFrame) -> Void) -> Bool {
        if rewind.hasRequestedStep {
            if readyForManualFrames(), let point = rewind.takeRequestedStep(enabled: supportsRewind) {
                prepareRewind()
                submitRewind(point, held: false)
            }
            return false
        }
        if paused {
            if requestedStep != nil {
                manual(.pausedStep)
            } else if liveCamera {
                if readyForManualFrames() { manual(.cameraPreview) }
            } else {
                suspendContinuousPlayback()
            }
            previousManualFrame = nil
            return true
        }

        let options = forward()
        if supportsRewind && options.controls.rewindHeld {
            previousManualFrame = nil
            if rewind.beginHeld() { prepareRewind() }
            if readyForManualFrames(), let point = rewind.advanceHeld() { submitRewind(point, held: true) }
            return false
        }
        endHeldRewind()
        if !startContinuousIfEligible(options), readyForManualFrames() {
            let count = options.followsReplay || !options.canChangeSpeed ? 1 : options.multiplier
            manual(.forward(options.controls, count: count))
        }
        return true
    }

    /// Retires the continuous clock's input before giving a job to the manual worker.
    func readyForManualFrames() -> Bool {
        suspendContinuousPlayback()
        guard !hasContinuousFrameInFlight else { return false }
        clockReady?()
        return true
    }

    @discardableResult
    func stopContinuousPlayback() -> Bool {
        guard isPlayingContinuously else { return false }
        isPlayingContinuously = false
        clock?.stop()
        return true
    }

    func suspendContinuousPlayback(discardingVideo: Bool = false, always: Bool = false) {
        guard isPlayingContinuously || discardingVideo || always else { return }
        isPlayingContinuously = false
        clock?.suspend(discardingVideo: discardingVideo)
    }

    func waitForContinuousFrame() {
        if hasContinuousFrameInFlight { clock?.stop() }
    }

    func takeContinuousDelivery() -> MacFrameClock.Delivery? {
        guard let delivery = clock?.takeDelivery() else { return nil }
        guestFrames += delivery.frames
        return delivery
    }

    func requestStep(_ controls: MacInputRouter.Snapshot) { step = .requested(controls) }
    func markStepSubmitted() { step = .submitted }
    func finishStep() { step = nil }

    func discardRequestedStep() {
        if case .requested = step { step = nil }
    }

    func submit(_ playback: MacFrameWorker.Playback, presentation: Presentation) {
        guard let worker, pending == nil else { return }
        pending = .playback(presentation)
        worker.submit(playback)
    }

    private func submitRewind(_ point: RewindHistory.Checkpoint, held: Bool) {
        guard let worker, pending == nil else { return }
        rewind.didSubmitStep()
        let request = MacFrameWorker.RewindRequest(point)
        pending = .rewind(request, held: held)
        worker.submit(request)
    }

    func cancelPendingPlayback() { pendingPresentation?.cancellation?.cancel() }

    private func cancelPendingRewind(heldOnly: Bool = false) {
        if case .rewind(let request, let held) = pending, !heldOnly || held { request.cancellation.cancel() }
    }

    func requestRewindStep() -> Bool { rewind.requestStep() }

    func appendCheckpoint(_ checkpoint: RewindHistory.Checkpoint) { rewind.append(checkpoint) }

    func endHeldRewind() {
        guard rewind.endHeld() else { return }
        cancelPendingRewind(heldOnly: true)
        audio?.clear()
    }

    func cancelRewind() {
        endHeldRewind()
        rewind.cancelRequest(workerHasRewind: hasPendingRewind)
        cancelPendingRewind()
    }

    func clearRewindHistory() {
        cancelRewind()
        rewind.removeAll()
    }

    func waitForAcceptedFrame() { worker?.waitForAcceptedFrame() }

    func takeWorkerDelivery() -> Delivery? {
        guard let pending, let delivery = worker?.takeDelivery() else { return nil }
        self.pending = nil
        switch (pending, delivery) {
        case (.playback(let presentation), .playback(let frame)):
            noteManualFrames(frame.frames)
            return .playback(frame, presentation)
        case (.rewind, .rewind(let rewind)):
            self.rewind.finishStep(rewind)
            if case .redrawn = rewind { completedOutsideClock += 1 }
            if case .stateRejected = rewind { clearRewindHistory() }
            return .rewind(rewind)
        default:
            assertionFailure("The playback worker returned a different job than it received.")
            return nil
        }
    }

    func noteManualFrames(_ count: Int) {
        completedOutsideClock += UInt64(count)
        guestFrames += count
    }

    func notePoll(performance: EmulationPerformance?) {
        guard let performance else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        if let previousPoll { performance.record(.mainRunLoopInterval, nanoseconds: start - previousPoll) }
        previousPoll = start
    }

    func noteManualFrameInterval(performance: EmulationPerformance?) {
        guard let performance else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        if let previousManualFrame { performance.record(.frameInterval, nanoseconds: start - previousManualFrame) }
        previousManualFrame = start
    }

    func measuredFrameRate(at now: Date) -> Int? {
        let interval = now.timeIntervalSince(sampledAt)
        guard interval >= 1 else { return nil }
        let rate = Int((Double(guestFrames - sampledFrame) / interval).rounded())
        sampledFrame = guestFrames
        sampledAt = now
        return rate
    }
}

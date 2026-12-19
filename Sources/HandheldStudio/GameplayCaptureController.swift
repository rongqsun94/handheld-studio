import Combine
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum RecordingState {
    case idle, recording, finishing
}

enum RecordingFormat: Sendable {
    case mp4, gif
}

@MainActor
final class GameplayCaptureController: ObservableObject {
    @Published private(set) var state: RecordingState = .idle
    @Published private(set) var format: RecordingFormat = .mp4
    @Published private(set) var errorMessage: String?

    var didSave: ((RecordingFormat, URL) -> Void)?
    var needsSoftwareFrames: Bool { recorder != nil }
    private(set) var lastImage: CGImage?

    fileprivate enum Recorder: Sendable {
        case mp4(GameplayRecorder)
        case gif(GameplayGIFRecorder)

        func finish(_ completion: @escaping (Result<URL, Error>) -> Void) {
            switch self {
            case .mp4(let movie): movie.finish(completion)
            case .gif(let gif): gif.finish(completion)
            }
        }
    }

    struct PreparedRecording: Sendable {
        fileprivate let format: RecordingFormat
        fileprivate let image: CGImage
        fileprivate let recorder: Recorder

        /// An unused encoder can finish its empty staging output and remove it without publishing a file.
        func discard() async {
            await withCheckedContinuation { continuation in
                recorder.finish { _ in continuation.resume() }
            }
        }
    }

    private var recorder: Recorder?
    private var completions: [() -> Void] = []
    private var suspendedMetal: (sessionID: UUID, delivery: MacVideoPresentation.MetalDelivery)?

    func writeScreenshot(_ frame: MacPresentedFrame, in session: MacCoreSession, to url: URL,
                         checkSession: () throws -> Void) async throws {
        let visible = try await frame.read(in: session)
        try Task.checkCancellation()
        try checkSession()
        guard let image = visible else { throw GameplayCaptureIssue.noVisibleFrame }
        let encoded = await Task.detached(priority: .userInitiated) { try Self.encodeScreenshotPNG(image) }.result
        try Task.checkCancellation()
        try checkSession()
        let png = try encoded.get()
        let saved = await Task.detached(priority: .userInitiated) { try Self.writeScreenshotPNG(png, to: url) }.result
        try checkSession()
        try saved.get()
    }

    nonisolated static func prepare(_ format: RecordingFormat, to url: URL, image: CGImage,
                                    framesPerSecond: Double, sampleRate: Double) async throws -> PreparedRecording {
        try await Task.detached(priority: .userInitiated) {
            let recorder: Recorder
            switch format {
            case .mp4:
                recorder = .mp4(try GameplayRecorder(destination: url, width: image.width, height: image.height,
                                                      framesPerSecond: framesPerSecond, sampleRate: sampleRate))
            case .gif:
                recorder = .gif(try GameplayGIFRecorder(destination: url, width: image.width, height: image.height,
                                                         framesPerSecond: framesPerSecond))
            }
            return PreparedRecording(format: format, image: image, recorder: recorder)
        }.value
    }

    func start(_ prepared: PreparedRecording) throws {
        guard state == .idle else { throw GameplayCaptureIssue.recordingInProgress }
        recorder = prepared.recorder
        lastImage = prepared.image
        format = prepared.format
        errorMessage = nil
        state = .recording
    }

    func startRecording(_ format: RecordingFormat, to url: URL, frame: MacPresentedFrame,
                        in session: MacCoreSession, video: MacVideoPresentation,
                        checkSession: () throws -> Void, isSessionCurrent: () -> Bool) async throws {
        guard let image = try await frame.read(in: session) else { throw GameplayCaptureIssue.noVisibleFrame }
        try checkSession()
        try Task.checkCancellation()
        let prepared = try await Self.prepare(format, to: url, image: image,
                                              framesPerSecond: session.metadata.framesPerSecond,
                                              sampleRate: session.metadata.sampleRate)
        var suspendedDelivery: MacVideoPresentation.MetalDelivery?
        do {
            try checkSession()
            try Task.checkCancellation()
            if let delivery = video.activeMetalDelivery, try await session.command({ delivery.setEnabled(false, in: $0) }) {
                suspendedDelivery = delivery
            }
            try checkSession()
            try Task.checkCancellation()
            try start(prepared)
            suspendedMetal = suspendedDelivery.map { (session.id, $0) }
        } catch {
            if let suspendedDelivery, isSessionCurrent(), video.activeMetalDelivery == suspendedDelivery {
                _ = try? await session.command { suspendedDelivery.setEnabled(true, in: $0) }
            }
            await prepared.discard()
            throw error
        }
    }

    func restoreMetalDeliveryIfIdle(in session: MacCoreSession?, video: MacVideoPresentation) {
        guard !needsSoftwareFrames, let suspendedMetal else { return }
        self.suspendedMetal = nil
        guard let session, session.id == suspendedMetal.sessionID,
              video.activeMetalDelivery == suspendedMetal.delivery else { return }
        session.perform { _ = suspendedMetal.delivery.setEnabled(true, in: $0) }
    }

    func append(frame: CGImage, audio: () -> [Int16]) {
        guard let recorder else { return }
        lastImage = frame
        let continuing: Bool
        switch recorder {
        case .mp4(let movie):
            continuing = audio().withUnsafeBufferPointer {
                movie.append(frame: frame, audio: $0.baseAddress, audioFrames: $0.count / 2)
            }
        case .gif(let gif):
            continuing = gif.append(frame: frame)
        }
        if !continuing { stop() }
    }

    func stop(afterAcceptedFrame: Bool = false, whenFinished: (() -> Void)? = nil) {
        if state == .idle {
            whenFinished?()
            return
        }
        if let whenFinished { completions.append(whenFinished) }
        guard recorder != nil else { return }
        if state != .finishing { state = .finishing }
        if !afterAcceptedFrame { finishAfterAcceptedFrame() }
    }

    func finishAfterAcceptedFrame() {
        guard state == .finishing, let recorder else { return }
        self.recorder = nil
        lastImage = nil
        let format = self.format
        recorder.finish { [weak self] result in
            MainActor.assumeIsolated { self?.didFinish(result, format: format) }
        }
    }

    private func didFinish(_ result: Result<URL, Error>, format: RecordingFormat) {
        let finished = completions
        completions.removeAll()
        state = .idle
        switch result {
        case .success(let url): didSave?(format, url)
        case .failure(let error): errorMessage = RuntimeAlerts.message(for: error)
        }
        finished.forEach { $0() }
    }

    private nonisolated static func encodeScreenshotPNG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw GameplayCaptureIssue.encodingFailed(.png, cause: nil)
        }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else {
            throw GameplayCaptureIssue.encodingFailed(.png, cause: nil)
        }
        return data as Data
    }

    private nonisolated static func writeScreenshotPNG(_ png: Data, to url: URL) throws {
        guard url.isFileURL, !url.hasDirectoryPath else { throw GameplayCaptureIssue.invalidDestination(.png, url) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try png.write(to: url, options: .atomic) }
        catch { throw GameplayCaptureIssue.publicationFailed(.png, destination: url, cause: error) }
    }
}

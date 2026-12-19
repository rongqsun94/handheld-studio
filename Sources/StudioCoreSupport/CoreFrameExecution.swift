import RetroBridge

/// Executes frame operations while the caller owns the native session exclusively.
public enum CoreFrameExecution {
    public struct Failure: Error, Sendable {
        public let diagnostic: String?
    }

    public static func apply(_ input: EmulationInput, to session: OpaquePointer) {
        rb_set_input(session, input.buttons, input.touchX, input.touchY, input.touchDown)
    }

    /// Returns a failure only when the core cannot complete the frame.
    public static func run(_ session: OpaquePointer, performance: EmulationPerformance? = nil) -> Failure? {
        let completed = performance?.measure(.coreFrame) { rb_run(session) } ?? rb_run(session)
        guard !completed else { return nil }
        return Failure(diagnostic: rb_error(session).map(String.init(cString:)))
    }

    /// Borrows interleaved stereo samples for `consume`. Its second argument is the frame count.
    /// The callback must consume or copy the samples before returning or calling the core again.
    public static func withAudioSamples<Output>(from session: OpaquePointer,
                                                _ consume: (UnsafePointer<Int16>, Int) -> Output) -> Output? {
        let chunk = rb_audio(session)
        guard let samples = chunk.samples, chunk.frames > 0 else { return nil }
        return consume(samples, chunk.frames)
    }
}

import Foundation

enum GameplayCaptureIssue: Error {
    enum Output: String, Sendable {
        case png = "PNG"
        case gif = "GIF"
        case mp4 = "MP4"
    }

    case noVisibleFrame
    case recordingInProgress
    case recordingUnavailableDuringReplay
    case invalidDestination(Output, URL)
    case invalidFormat(Output)
    case stagingFailed(Output, destination: URL, cause: any Error)
    case startupFailed(Output, cause: (any Error)?)
    case encodingFailed(Output, cause: (any Error)?)
    case encoderBusy(Output)
    case emptyRecording(Output)
    case alreadyFinished(Output)
    case finalizationFailed(Output, cause: (any Error)?)
    case publicationFailed(Output, destination: URL, cause: any Error)
}

enum MacCartridgeSaveError: Error, Equatable, Sendable {
    case invalidSourceFile
    case sizeMismatch
    case sourceSizeChanged
    case invalidGameBoyClock
    case writeMemoryFailed
    case noImportableSave
    case noExportableSave
    case cannotAccessGameBoyClock
    case cannotExportGameBoyClock
    case clockedExportOverwritesActiveSave
    case exportOverwritesOtherActiveSave(name: String)
    case restartToReadImportedSave
    case unreadableSavedFile(name: String)
    case savedFileChanged
    case unsupportedDSFormatOrSize
    case noCashIncomplete
    case noCashUnsupportedCompression
    case noCashExceedsCapacity
    case deSmuMEIncompleteFooter
    case deSmuMEUnsupportedVersion
    case deSmuMEInvalidRecordedSize
    case deSmuMEFooterPositionMismatch
    case deSmuMEExceedsCapacity
}

public enum DSBootIssue: Error, Sendable {
    case missingSystemFiles
    case unreadableSecureArea

    public init?(coreDiagnostic: String) {
        if coreDiagnostic.contains("The Nintendo DS cartridge secure area could not be decoded.") {
            self = .unreadableSecureArea
        } else if coreDiagnostic.contains("encrypted and needs native NDS BIOS files") {
            self = .missingSystemFiles
        } else {
            return nil
        }
    }
}

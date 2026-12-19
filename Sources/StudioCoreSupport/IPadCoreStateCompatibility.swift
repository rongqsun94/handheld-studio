import ROMCatalog

/// The same-image native manifest supplies the format. Only the known pre-manifest
/// framework builds for that SDK may enter the format from an older exact-ID save.
struct IPadCoreStateCompatibility: Sendable {
    let identifier: String
    private let legacyBuildIDs: Set<String>

    static func verified(platform: ROMPlatform, target: SoftwareEmulationWorker.Configuration.IPadCoreTarget,
                         buildID: String, format: String?, capabilities: UInt64?) throws -> Self? {
        let contract: IPadCoreStateRegistry.Contract
        switch platform {
        case .gb, .gbc, .gba:
            contract = IPadCoreStateRegistry.mgba
        case .nds:
            contract = IPadCoreStateRegistry.melonDS
        default:
            throw SoftwareEmulationError.unsupportedPlatform
        }
        guard isBuildID(buildID), capabilities == contract.capabilities else {
            throw SoftwareEmulationError.invalidBundledCoreManifest(platform)
        }
        guard let format else { return nil }
        guard format == contract.format else { throw SoftwareEmulationError.invalidBundledCoreManifest(platform) }
        return Self(identifier: "\(target.rawValue)/\(format)", legacyBuildIDs: contract.legacyBuildIDs[target.rawValue] ?? [])
    }

    func accepts(stored: String, contract: String?, for current: String) -> Bool {
        let saved = stored.split(separator: "/", omittingEmptySubsequences: false)
        let active = current.split(separator: "/", omittingEmptySubsequences: false)
        guard saved.count == 3, active.count == 3, saved[0] == active[0], saved[2] == active[2],
              Self.isBuildID(saved[1]) else { return false }
        if let contract { return contract == identifier }
        return legacyBuildIDs.contains(String(saved[1]))
    }

    private static func isBuildID(_ value: some StringProtocol) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

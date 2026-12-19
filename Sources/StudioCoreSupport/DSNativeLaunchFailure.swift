import RetroBridge
import ROMCatalog

/// Preserves a DS launch reason and the original diagnostic independently of presentation language.
public struct DSNativeLaunchFailure: Error, Sendable {
    private let code: UInt32
    public var reason: RBDSLaunchReason { RBDSLaunchReason(rawValue: code) }
    public let systemError: Int32?
    public let requestedScale: UInt32?
    public let legacyDiagnostic: String

    public init?(_ native: RBDSLaunchDiagnostic, legacyDiagnostic: String) {
        guard native.reason != RB_DS_LAUNCH_NONE else { return nil }
        code = native.reason.rawValue
        systemError = native.systemError > 0 ? native.systemError : nil
        requestedScale = native.resolution > 0 ? native.resolution : nil
        self.legacyDiagnostic = legacyDiagnostic
    }

    public var bootIssue: DSBootIssue? {
        switch reason {
        case RB_DS_LAUNCH_SECURE_AREA_NEEDS_BIOS: .missingSystemFiles
        case RB_DS_LAUNCH_SECURE_AREA_UNREADABLE: .unreadableSecureArea
        default: nil
        }
    }

    public var rendererScale: UInt32? {
        switch reason {
        case RB_DS_LAUNCH_RESOLUTION_INVALID, RB_DS_LAUNCH_RESOLUTION_REQUIRES_NATIVE,
             RB_DS_LAUNCH_OPENGL_BUILD_UNAVAILABLE, RB_DS_LAUNCH_OPENGL_CORE_UNAVAILABLE,
             RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED: requestedScale
        default: nil
        }
    }

    public var coreDetail: String? {
        guard !legacyDiagnostic.isEmpty else { return nil }
        switch reason {
        case RB_DS_LAUNCH_CORE_OPEN_FAILED, RB_DS_LAUNCH_CONTENT_READ_FAILED, RB_DS_LAUNCH_CONTENT_REJECTED,
             RB_DS_LAUNCH_DOWNLOAD_PLAY_BOOT_FAILED, RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED: return legacyDiagnostic
        default: return nil
        }
    }
}

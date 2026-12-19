import CryptoKit
import Darwin
import Foundation
import ROMCatalog
import RetroBridge
import Testing
@testable import StudioCoreSupport

@Test
func dsBootIssueDistinguishesMissingImagesFromAnUnreadableSecureArea() {
    #expect(DSBootIssue(coreDiagnostic: "The loaded ROM is encrypted and needs native NDS BIOS files, but they're not loaded.")
            == .missingSystemFiles)
    #expect(DSBootIssue(coreDiagnostic: "The Nintendo DS cartridge secure area could not be decoded.")
            == .unreadableSecureArea)
    #expect(DSBootIssue(coreDiagnostic: "The NDS firmware could not be opened.") == nil)
}

@Test
func softwareLaunchFailuresPreserveTypedDSBootDiagnostics() {
    let cases: [(String, DSBootIssue)] = [
        ("The loaded ROM is encrypted and needs native NDS BIOS files, but they're not loaded.", .missingSystemFiles),
        ("The Nintendo DS cartridge secure area could not be decoded.", .unreadableSecureArea)
    ]
    for (diagnostic, expected) in cases {
        guard case .dsBootFailed(let issue, let detail) = SoftwareEmulationError.launchFailure(
            diagnostic: diagnostic, platform: .nds
        ) else {
            Issue.record("Expected a typed DS boot error")
            continue
        }
        #expect(issue == expected)
        #expect(detail == diagnostic)
    }

    let unclassified = "A BIOS file was not readable."
    guard case .launchFailed(let dsDetail, needsDSSystemFiles: true) = SoftwareEmulationError.launchFailure(
        diagnostic: unclassified, platform: .nds
    ) else {
        Issue.record("Expected the existing DS system file guidance")
        return
    }
    #expect(dsDetail == unclassified)

    guard case .launchFailed(let gbaDetail, needsDSSystemFiles: false) = SoftwareEmulationError.launchFailure(
        diagnostic: unclassified, platform: .gba
    ) else {
        Issue.record("Unexpected DS guidance for a GBA launch error")
        return
    }
    #expect(gbaDetail == unclassified)
}

@Test
func nativeDSFailureUsesTheStructuredReasonAndPreservesDetails() throws {
    let legacy = "The Nintendo DS cartridge secure area could not be decoded."
    let socket = RBDSLaunchDiagnostic(reason: RB_DS_LAUNCH_WIFI_BIND_FAILED, systemError: EADDRINUSE, resolution: 1)
    guard case .dsLaunchFailed(let failure) = SoftwareEmulationError.launchFailure(
        diagnostic: legacy, platform: .nds, native: socket
    ) else {
        Issue.record("Expected the native wireless reason to win over the legacy diagnostic")
        return
    }
    #expect(failure.reason == RB_DS_LAUNCH_WIFI_BIND_FAILED && failure.systemError == EADDRINUSE)
    #expect(failure.legacyDiagnostic == legacy && failure.bootIssue == nil && failure.rendererScale == nil)

    let secure = RBDSLaunchDiagnostic(reason: RB_DS_LAUNCH_SECURE_AREA_NEEDS_BIOS, systemError: 0, resolution: 3)
    guard case .dsBootFailed(let issue, let detail) = SoftwareEmulationError.launchFailure(
        diagnostic: "Native core diagnostic", platform: .nds, native: secure
    ) else {
        Issue.record("Expected DS system setup guidance from the native boot reason")
        return
    }
    #expect(issue == .missingSystemFiles && detail == "Native core diagnostic")
    let renderer = RBDSLaunchDiagnostic(reason: RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED, systemError: 0, resolution: 4)
    let rendererFailure = try #require(DSNativeLaunchFailure(renderer, legacyDiagnostic: "A driver rejected the surface."))
    #expect(rendererFailure.rendererScale == 4 && rendererFailure.coreDetail == "A driver rejected the surface.")
}

@Test
func sharedDSLaunchAlertsRenderBothLanguagesAndKeepDiagnostics() throws {
    let native = RBDSLaunchDiagnostic(reason: RB_DS_LAUNCH_OPENGL_INITIALIZATION_FAILED, systemError: EIO, resolution: 4)
    let diagnostic = "Driver rejected the surface at 100%."
    let failure = try #require(DSNativeLaunchFailure(native, legacyDiagnostic: diagnostic))
    let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)).localizedDescription
    let unknown = RBDSLaunchDiagnostic(reason: RBDSLaunchReason(rawValue: 999), systemError: 0, resolution: 0)
    let unknownFailure = try #require(DSNativeLaunchFailure(unknown, legacyDiagnostic: diagnostic))
    let missingDiagnostic = try #require(DSNativeLaunchFailure(unknown, legacyDiagnostic: ""))

    for language in ["en", "zh-Hans"] {
        let url = try #require(DSNativeLaunchAlerts.resources.url(forResource: language, withExtension: "lproj"))
        let bundle = try #require(Bundle(url: url))
        let expected = language == "en"
            ? "Could not initialize the DS OpenGL renderer.\n\(diagnostic)\nThe requested resolution is 4×.\nSystem error \(EIO). \(cause)"
            : "无法初始化 DS OpenGL 渲染。\n\(diagnostic)\n请求的分辨率为 4×。\n系统错误 \(EIO)。\(cause)"
        #expect(DSNativeLaunchAlerts.message(for: failure, in: bundle) == expected)
        #expect(DSNativeLaunchAlerts.message(for: unknownFailure, in: bundle) == diagnostic)
        let fallback = language == "en" ? "Could not start the DS session." : "无法启动 DS 会话。"
        #expect(DSNativeLaunchAlerts.message(for: missingDiagnostic, in: bundle) == fallback)
    }
}

@Test
@MainActor
func softwareWorkerReportsTypedDSCoreLoadFailure() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "handheld-ds-load-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let core = directory.appending(path: "Missing DS core.dylib")
    let configuration = SoftwareEmulationWorker.Configuration(id: UUID(), platform: .nds, core: core,
        rom: directory.appending(path: "Game.nds"), saveFolder: directory.appending(path: "Saves"),
        contentID: "test-ds", coreBuildID: "missing")
    let worker = SoftwareEmulationWorker(audio: AudioOutput())
    do {
        _ = try await worker.open(configuration)
        Issue.record("Opening a missing DS core unexpectedly succeeded")
    } catch SoftwareEmulationError.dsLaunchFailed(let failure) {
        #expect(failure.reason == RB_DS_LAUNCH_CORE_OPEN_FAILED)
        #expect(failure.coreDetail?.contains(core.lastPathComponent) == true)
    }
}

@Test
func dsSystemImagesFallsBackFromInvalidPreferredBIOSAndFindsRenamedFirmware() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: "DSSystemImages-\(UUID())")
    let preferred = folder.appending(path: "melonDS DS")
    try files.createDirectory(at: preferred, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    let preferredBIOS = preferred.appending(path: "bios7.bin")
    let rootBIOS = folder.appending(path: "bios7.bin")
    try Data([0]).write(to: preferredBIOS)
    let bios7 = Data(repeating: 0x11, count: 16 * 1024)
    try bios7.write(to: rootBIOS)
    let bios9 = Data(repeating: 0x22, count: 4 * 1024)
    try bios9.write(to: preferred.appending(path: "bios9.bin"))

    // Generated test data carries just the profile fields required for discovery.
    var ntr = Data(repeating: 0, count: 128 * 1024)
    ntr.replaceSubrange(8..<12, with: "MAC1".utf8)
    ntr[0x1d] = 0x20
    ntr[0x1e] = 0xff
    ntr[0x1f] = 0xff
    ntr[0x20] = 0xc0
    ntr[0x21] = 0x3f
    let renamed = preferred.appending(path: "my handheld's profile.bin")
    try ntr.write(to: renamed)
    var twl = ntr
    twl[0x1d] = 0x57
    try twl.write(to: folder.appending(path: "firmware.bin"))
    var backup = ntr
    backup[1] = 0x41
    try backup.write(to: preferred.appending(path: "backup.bak"))

    let images = DSSystemImages(folder: folder)
    #expect(images.isComplete)
    #expect(try images.readAvailable() == [.bios7: bios7, .bios9: bios9, .firmware: ntr])

    try Data([9]).write(to: rootBIOS)
    #expect(throws: DSSystemImages.Issue.changedImage(.bios7)) { try images.readAvailable() }
    #expect(DSSystemImages(folder: folder).status(.bios7) == .invalid)
    try files.removeItem(at: preferredBIOS)
    try files.removeItem(at: rootBIOS)
    #expect(DSSystemImages(folder: folder).status(.bios7) == .missing)

    ntr[0x20] = 0
    ntr[0x21] = 0
    try ntr.write(to: renamed)
    try files.removeItem(at: folder.appending(path: "firmware.bin"))
    #expect(DSSystemImages(folder: folder).status(.firmware) == .invalid)
}

@Test
func dsSystemImagesKeepExistingFilesWhenWorkingCopiesCollide() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "DSWorkingCollision-\(UUID())")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let images: [DSSystemImages.Kind: Data] = [.bios7: Data(repeating: 0x17, count: 16 * 1024)]
    let previous = root.appending(path: "Previous", directoryHint: .isDirectory)
    try DSWorkingImages.seed(images, at: previous, existingImages: .requireRegularFile)

    let blocked = root.appending(path: "Blocked")
    let marker = Data("Keep this file".utf8)
    try marker.write(to: blocked)
    #expect(throws: DSWorkingImages.Issue.invalidDirectory) {
        try DSWorkingImages.seed(images, at: blocked, existingImages: .preserve, reusing: previous)
    }
    #expect(try Data(contentsOf: blocked) == marker)

    let working = root.appending(path: "Working", directoryHint: .isDirectory)
    let imageDirectory = working.appending(path: "bios7.bin", directoryHint: .isDirectory)
    try files.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
    let existing = imageDirectory.appending(path: "Existing")
    try marker.write(to: existing)
    #expect(throws: DSWorkingImages.Issue.invalidImage(.bios7)) {
        try DSWorkingImages.seed(images, at: working, existingImages: .requireRegularFile, reusing: previous)
    }
    try DSWorkingImages.seed(images, at: working, existingImages: .preserve)
    #expect(try Data(contentsOf: existing) == marker)
    #expect(try Data(contentsOf: previous.appending(path: "bios7.bin")) == images[.bios7])
}

@Test @MainActor
func softwareDSWorkingImagesKeepTheirPerGameIdentityAndGuestChanges() async throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "DSWorkingImages-\(UUID())", directoryHint: .isDirectory)
    let source = root.appending(path: "Original Images", directoryHint: .isDirectory)
    let saveFolder = root.appending(path: "One Game", directoryHint: .isDirectory)
    try files.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }

    let bios7 = Data(repeating: 0x17, count: 16 * 1024)
    let bios9 = Data(repeating: 0x19, count: 4 * 1024)
    var firmware = Data(repeating: 0, count: 128 * 1024)
    firmware.replaceSubrange(8..<12, with: "MAC0".utf8)
    firmware.replaceSubrange(0x1d...0x21, with: [0x20, 0xff, 0xff, 0xc0, 0x3f])
    let originalFirmware = source.appending(path: "Firmware Backup.bin")
    try bios7.write(to: source.appending(path: "bios7.bin"))
    try firmware.write(to: originalFirmware)

    // Opening a missing core still exercises system setup without cartridge or core fixtures.
    let configuration = SoftwareEmulationWorker.Configuration(
        id: UUID(), platform: .nds, core: root.appending(path: "missing.dylib"),
        rom: root.appending(path: "missing.nds"), saveFolder: saveFolder,
        dsImagesFolder: source, contentID: "test", coreBuildID: "test"
    )
    let worker = SoftwareEmulationWorker(audio: AudioOutput(collectsPerformance: false))
    await #expect(throws: SoftwareEmulationError.self) { try await worker.open(configuration) }
    let builtIn = saveFolder.appending(path: "System/built-in", directoryHint: .isDirectory)
    #expect(try files.contentsOfDirectory(atPath: builtIn.path).isEmpty)

    try bios9.write(to: source.appending(path: "bios9.bin"))
    let identity = SHA256.hash(data: bios7 + bios9 + firmware).map { String(format: "%02x", $0) }.joined()
    let working = saveFolder.appending(path: "System/\(identity)", directoryHint: .isDirectory)
    let workingFirmware = working.appending(path: "firmware.bin")
    let workingBIOS = working.appending(path: "bios9.bin")
    await #expect(throws: SoftwareEmulationError.self) { try await worker.open(configuration) }
    #expect(try Data(contentsOf: workingFirmware) == firmware)
    #expect(try Data(contentsOf: workingBIOS) == bios9)

    var changed = firmware
    changed[100] = 0x42
    try changed.write(to: workingFirmware)
    try files.removeItem(at: workingBIOS)
    await #expect(throws: SoftwareEmulationError.self) { try await worker.open(configuration) }
    #expect(try Data(contentsOf: workingFirmware) == changed)
    #expect(try Data(contentsOf: originalFirmware) == firmware)
    #expect(try Data(contentsOf: workingBIOS) == bios9)
}

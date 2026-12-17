import AppKit
import ApplicationServices
import Darwin
import Foundation

// Run from the project directory in a logged-in macOS desktop session.
guard CommandLine.arguments.dropFirst() == ["--run"] else {
    print("Usage: swift Tests/verify-ryubing-launch.swift --run")
    print("Opens the packaged Studio and its 2048 sample in an isolated Ryubing session.")
    exit(CommandLine.arguments.count == 1 ? 0 : 2)
}

struct VerificationError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

struct LibraryEntry: Codable {
    let id: UUID
    let url: URL
    let platform: String
    let preferredSwitchEngine: String?
    var lastPlayed: Date?
}

func executable(of pid: pid_t) -> URL? {
    var bytes = [UInt8](repeating: 0, count: 4 * Int(PATH_MAX))
    let result = bytes.withUnsafeMutableBytes { buffer in
        proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
    }
    guard result > 0 else { return nil }
    let path = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
}

func children(of pid: pid_t) -> [pid_t] {
    let capacity = max(16, Int(proc_listchildpids(pid, nil, 0)) + 16)
    var pids = [pid_t](repeating: 0, count: capacity)
    let count = pids.withUnsafeMutableBytes { buffer in
        proc_listchildpids(pid, buffer.baseAddress, Int32(buffer.count))
    }
    return pids.prefix(max(0, Int(count))).filter { $0 > 0 }
}

func ownedEngine(studioPID: pid_t, engineExecutable: URL) -> pid_t? {
    let applications = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
    return (children(of: studioPID) + applications.map(\.processIdentifier))
        .first { executable(of: $0) == engineExecutable }
}

func gameWindow(of pid: pid_t) -> String? {
    func matches(_ title: String) -> Bool {
        title.hasPrefix("Ryujinx 1.3.3") && title.contains(" - 2048 v1.1.0") && title.contains("(64-bit)")
    }

    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                             kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid {
        if let title = window[kCGWindowName as String] as? String, matches(title) { return title }
    }

    guard AXIsProcessTrusted() else { return nil }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.25)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
          let accessibleWindows = value as? [AXUIElement] else { return nil }
    for window in accessibleWindows {
        var caption: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &caption) == .success,
           let title = caption as? String, matches(title) { return title }
    }
    return nil
}

func waitForEvents() {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
}

func stop(_ pid: pid_t, executable expected: URL) {
    guard executable(of: pid) == expected else { return }
    _ = kill(pid, SIGTERM)
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while executable(of: pid) == expected, ProcessInfo.processInfo.systemUptime < deadline {
        waitForEvents()
    }
    if executable(of: pid) == expected { _ = kill(pid, SIGKILL) }
}

func verify() throws {
    guard CGPreflightScreenCaptureAccess() || AXIsProcessTrusted() else {
        throw VerificationError("Allow Screen Recording or Accessibility for the terminal to inspect the game window.")
    }
    let manager = FileManager.default
    let root = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true)
    let studio = root.appending(path: "dist/Handheld Studio.app/Contents/MacOS/HandheldStudio")
        .standardizedFileURL.resolvingSymlinksInPath()
    let engineBundle = root.appending(path: "dist/Engines/Ryujinx.app")
    let engineRelativePath = "Contents/MacOS/Ryujinx"
    let fixture = root.appending(path: "dist/Handheld Studio.app/Contents/Resources/Test Games/2048-switch.nro")
        .standardizedFileURL.resolvingSymlinksInPath()
    guard manager.isExecutableFile(atPath: studio.path),
          manager.isExecutableFile(atPath: engineBundle.appending(path: engineRelativePath).path),
          manager.isReadableFile(atPath: fixture.path) else {
        throw VerificationError("Build the packaged Studio with test games and stage Ryujinx.app in dist/Engines.")
    }
    let applications = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
    guard !applications.contains(where: {
        $0.bundleIdentifier == "org.ryujinx.Ryujinx" ||
            $0.executableURL?.standardizedFileURL.resolvingSymlinksInPath() == studio
    }) else {
        throw VerificationError("Close any running Ryujinx or packaged Studio session before testing.")
    }

    let work = manager.temporaryDirectory.appending(path: "HandheldRyubingProof-\(UUID())", directoryHint: .isDirectory)
    let studioData = work.appending(path: "Studio", directoryHint: .isDirectory)
    let engineProfile = work.appending(path: "Ryubing Profile", directoryHint: .isDirectory)
    let testBundle = work.appending(path: "Ryujinx.app", directoryHint: .isDirectory)
    let library = studioData.appending(path: "Library.json")
    let sessionProfile = engineProfile.appending(path: "system/Profiles.json")
    try manager.createDirectory(at: studioData, withIntermediateDirectories: true)
    try manager.copyItem(at: engineBundle, to: testBundle)
    defer { try? manager.removeItem(at: testBundle) }
    let testExecutable = testBundle.appending(path: engineRelativePath).standardizedFileURL.resolvingSymlinksInPath()
    print("Verification files: \(work.path)")

    let entry = LibraryEntry(id: UUID(), url: fixture, platform: "switchConsole", preferredSwitchEngine: "ryubing")
    try JSONEncoder().encode([entry]).write(to: library, options: .atomic)
    let process = Process()
    process.executableURL = studio
    process.currentDirectoryURL = work
    process.arguments = ["--open-rom", fixture.path, "-ryubingPath", testBundle.path]
    process.environment = ProcessInfo.processInfo.environment.merging([
        "HANDHELD_DATA": studioData.path,
        "HANDHELD_STUDIO_RYUBING_APP": testBundle.path,
        "HANDHELD_STUDIO_RYUBING_PROFILE": engineProfile.path,
    ]) { _, replacement in replacement }
    let log = work.appending(path: "studio.log")
    try Data().write(to: log)
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    process.standardOutput = output
    process.standardError = output
    try process.run()

    var enginePID: pid_t?
    defer {
        let pid = enginePID ?? ownedEngine(studioPID: process.processIdentifier, engineExecutable: testExecutable)
        if let pid { stop(pid, executable: testExecutable) }
        if process.isRunning { stop(process.processIdentifier, executable: studio) }
    }

    let deadline = ProcessInfo.processInfo.systemUptime + 30
    var firstWindow: TimeInterval?
    while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
        if enginePID == nil {
            enginePID = ownedEngine(studioPID: process.processIdentifier, engineExecutable: testExecutable)
        }
        if let enginePID, let title = gameWindow(of: enginePID) {
            let now = ProcessInfo.processInfo.systemUptime
            if firstWindow == nil { firstWindow = now }
            if let firstWindow, now - firstWindow >= 1,
               let bytes = try? Data(contentsOf: library),
               let games = try? JSONDecoder().decode([LibraryEntry].self, from: bytes),
               games.count == 1, let game = games.first,
               game.id == entry.id, game.url == fixture, game.platform == entry.platform,
               game.preferredSwitchEngine == "ryubing", game.lastPlayed != nil,
               (try? String(contentsOf: sessionProfile, encoding: .utf8))?.contains("RyuPlayer") == true {
                print("PASS packaged Studio opened 2048 in Ryubing and recorded the isolated profile and last-played time.")
                print("Game window: \(title)")
                return
            }
        } else {
            firstWindow = nil
        }
        waitForEvents()
    }
    throw VerificationError("Studio did not show the 2048 window and record the launch in Ryubing. See \(work.path).")
}

do {
    try verify()
} catch {
    FileHandle.standardError.write(Data("Ryubing verification failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}

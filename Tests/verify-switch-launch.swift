import AppKit
import ApplicationServices
import Foundation

// Run from the project directory. This opens two actual app windows.
guard CommandLine.arguments.dropFirst() == ["--run"] else {
    print("Usage: swift Tests/verify-switch-launch.swift --run")
    print("Runs the packaged application and opens the bundled 2048 sample in Eden.")
    exit(CommandLine.arguments.count == 1 ? 0 : 2)
}

struct VerificationError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

func axValue<T>(_ element: AXUIElement, _ key: String) -> T? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
    return result as? T
}

func descendants(_ element: AXUIElement, depth: Int = 7) -> [AXUIElement] {
    guard depth > 0 else { return [element] }
    let children: [AXUIElement] = axValue(element, kAXChildrenAttribute) ?? []
    return [element] + children.flatMap { descendants($0, depth: depth - 1) }
}

func windows(_ pid: pid_t) -> [AXUIElement] {
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.25)
    return axValue(application, kAXWindowsAttribute) ?? []
}

func strings(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { axValue(element, $0) }
}

@discardableResult
func press(_ title: String, in elements: [AXUIElement], whenTextContains phrase: String) -> Bool {
    guard elements.contains(where: { strings($0).contains { $0.contains(phrase) } }),
          let button = elements.first(where: {
              (axValue($0, kAXRoleAttribute) as String?) == kAXButtonRole && strings($0).contains(title)
          }) else { return false }
    return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
}

func application(at executable: URL) -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first {
        !$0.isTerminated && $0.executableURL?.standardizedFileURL.resolvingSymlinksInPath() == executable
    }
}

func allowEvents() {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
}

func verify() throws {
    guard AXIsProcessTrusted() else {
        throw VerificationError("Accessibility permission is required for the terminal running this test.")
    }

    let manager = FileManager.default
    let root = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true)
    let studio = root.appending(path: "dist/Handheld Studio.app/Contents/MacOS/HandheldStudio")
        .standardizedFileURL.resolvingSymlinksInPath()
    let edenBundle = root.appending(path: "dist/Engines/eden.app")
    let fixture = root.appending(path: "dist/Handheld Studio.app/Contents/Resources/Test Games/2048-switch.nro")
    guard manager.isExecutableFile(atPath: studio.path),
          manager.isExecutableFile(atPath: edenBundle.appending(path: "Contents/MacOS/eden").path),
          manager.isReadableFile(atPath: fixture.path) else {
        throw VerificationError("The packaged Handheld Studio, Eden and bundled 2048 fixture are required in dist.")
    }
    guard application(at: studio) == nil else {
        throw VerificationError("Close the existing Handheld Studio session before testing.")
    }

    let work = manager.temporaryDirectory.appending(path: "HandheldSwitchProof-\(UUID())", directoryHint: .isDirectory)
    let temporaryBundle = work.appending(path: "Engine/eden.app")
    let temporaryEden = temporaryBundle.appending(path: "Contents/MacOS/eden").standardizedFileURL.resolvingSymlinksInPath()
    let profile = work.appending(path: "Studio")
    let data = work.appending(path: "Eden/data")
    let config = work.appending(path: "Eden/config/eden")
    let cache = work.appending(path: "Eden/cache")
    let home = work.appending(path: "home")
    for directory in [temporaryBundle.deletingLastPathComponent(), profile, data, config, cache, home] {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    print("Verification files: \(work.path)")
    try manager.copyItem(at: edenBundle, to: temporaryBundle)
    try "[UI]\ncheck_for_updates\\default=false\ncheck_for_updates=false\n"
        .write(to: config.appending(path: "qt-config.ini"), atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = studio
    process.currentDirectoryURL = work
    process.arguments = ["--open-rom", fixture.path, "-edenPath", temporaryBundle.path]
    process.environment = ProcessInfo.processInfo.environment.merging([
        "HANDHELD_DATA": profile.path,
        "HANDHELD_STUDIO_EDEN_APP": temporaryBundle.path,
        "HOME": home.path,
        "CFFIXED_USER_HOME": home.path,
        "XDG_DATA_HOME": data.path,
        "XDG_CONFIG_HOME": config.deletingLastPathComponent().path,
        "XDG_CACHE_HOME": cache.path,
    ]) { _, replacement in replacement }

    let studioLog = work.appending(path: "studio.log")
    try Data().write(to: studioLog)
    let output = try FileHandle(forWritingTo: studioLog)
    defer { try? output.close() }
    process.standardOutput = output
    process.standardError = output
    try process.run()
    defer {
        if let eden = application(at: temporaryEden) {
            _ = eden.terminate()
            let start = ProcessInfo.processInfo.systemUptime
            while !eden.isTerminated, ProcessInfo.processInfo.systemUptime - start < 3 {
                for window in windows(eden.processIdentifier) {
                    press("Yes", in: descendants(window), whenTextContains: "Are you sure you want to close Eden?")
                }
                allowEvents()
            }
            if !eden.isTerminated { _ = eden.forceTerminate() }
        }
        if process.isRunning { process.terminate() }
    }

    let start = ProcessInfo.processInfo.systemUptime
    var firstFrame: TimeInterval?
    while process.isRunning, ProcessInfo.processInfo.systemUptime - start < 30 {
        if let eden = application(at: temporaryEden) {
            let gameWindows = windows(eden.processIdentifier)
            for window in gameWindows {
                let elements = descendants(window)
                press("No", in: elements, whenTextContains: "Decryption keys are missing. Install them now?")
                guard strings(window).contains(where: { $0.contains("2048 (64-bit)") && $0.contains("MoltenVK") }),
                      let rate = elements.lazy.flatMap({ strings($0) }).first(where: {
                          $0.range(of: #"Game: [1-9][0-9]* FPS"#, options: .regularExpression) != nil
                      }) else { continue }
                let now = ProcessInfo.processInfo.systemUptime
                if firstFrame == nil { firstFrame = now }
                guard let firstFrame, now - firstFrame >= 1.5 else { continue }

                let library = try Data(contentsOf: profile.appending(path: "Library.json"))
                let games = try JSONSerialization.jsonObject(with: library) as? [[String: Any]]
                guard games?.contains(where: {
                    ($0["url"] as? String)?.contains(fixture.lastPathComponent) == true
                        && ($0["platform"] as? String) == "switchConsole"
                        && $0["lastPlayed"] is NSNumber
                }) == true else { continue }
                let log = data.appending(path: "eden/log/eden_log.txt")
                guard (try? String(contentsOf: log, encoding: .utf8))?.contains("Loading 2048") == true else { continue }
                print("PASS packaged Studio imported and launched 2048 in isolated Eden (\(rate), MoltenVK).")
                print("Eden log: \(log.path)")
                return
            }
        }
        allowEvents()
    }
    throw VerificationError("Timed out before Eden rendered 2048 and Studio recorded the launch. See \(work.path).")
}

do {
    try verify()
} catch {
    FileHandle.standardError.write(Data("Switch verification failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}

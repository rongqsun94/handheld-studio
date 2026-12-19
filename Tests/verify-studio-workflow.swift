import AppKit
import ApplicationServices
import Foundation

// Run explicitly on a desktop Mac with Accessibility enabled for the test runner.
let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2 else {
    print("Usage: swift Tests/verify-studio-workflow.swift HANDHELD_STUDIO.app SECOND_DS_ROM.nds")
    exit(2)
}
let appBundle = URL(fileURLWithPath: arguments[arguments.startIndex], isDirectory: true)
let secondROM = URL(fileURLWithPath: arguments[arguments.index(after: arguments.startIndex)])

struct ProbeError: LocalizedError {
    let description: String
    var errorDescription: String? { description }
}

func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
    return result as? T
}

func descendants(_ element: AXUIElement, depth: Int = 10) -> [AXUIElement] {
    guard depth > 0 else { return [element] }
    let children: [AXUIElement] = value(element, kAXChildrenAttribute) ?? []
    return [element] + children.flatMap { descendants($0, depth: depth - 1) }
}

func labels(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { value(element, $0) }
}

func verify() throws {
    guard AXIsProcessTrusted() else { throw ProbeError(description: "Local Accessibility permission is unavailable") }
    let host = appBundle.appending(path: "Contents/Resources/Test Games/quina.nds")
    let executable = appBundle.appending(path: "Contents/MacOS/HandheldStudio")
    let files = FileManager.default
    guard files.isExecutableFile(atPath: executable.path), files.isReadableFile(atPath: host.path),
          files.isReadableFile(atPath: secondROM.path), secondROM.pathExtension.lowercased() == "nds",
          secondROM.resolvingSymlinksInPath() != host.resolvingSymlinksInPath() else {
        throw ProbeError(description: "The app needs the bundled Quina sample and a readable second DS cartridge")
    }
    let profile = files.temporaryDirectory.appending(path: "handheld-studio-workflow-\(UUID())", directoryHint: .isDirectory)
    try files.createDirectory(at: profile, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: profile) }
    let hostID = UUID().uuidString
    try JSONSerialization.data(withJSONObject: [
        ["id": hostID, "url": host.absoluteString, "platform": "ds", "catalogName": "Quina"],
        ["id": UUID().uuidString, "url": secondROM.absoluteString, "platform": "ds", "catalogName": "DS Wireless Test"],
    ]).write(to: profile.appending(path: "Library.json"))

    let process = Process()
    process.executableURL = executable
    process.currentDirectoryURL = profile
    process.arguments = ["--open-rom", host.path, "-AppleLanguages", "(zh-Hans)"]
    process.environment = ProcessInfo.processInfo.environment.merging(["HANDHELD_DATA": profile.path]) { _, test in test }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
        if process.isRunning { process.terminate() }
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    let application = AXUIElementCreateApplication(process.processIdentifier)
    AXUIElementSetMessagingTimeout(application, 0.25)
    func elements() -> [AXUIElement] {
        let windows: [AXUIElement] = value(application, kAXWindowsAttribute) ?? []
        return windows.flatMap { descendants($0) }
    }
    func button(_ title: String, in elements: [AXUIElement]) -> AXUIElement? {
        elements.first { element in
            (value(element, kAXRoleAttribute) as String?) == kAXButtonRole &&
                (value(element, kAXSubroleAttribute) as String?) != kAXCloseButtonSubrole &&
                (value(element, kAXEnabledAttribute) as Bool?) != false && labels(element).contains(title)
        }
    }
    func wait(_ description: String, for condition: ([AXUIElement]) -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            if condition(elements()) { return }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        }
        throw ProbeError(description: "Timed out at \(description); visible elements: \(elements().flatMap(labels))")
    }
    func press(_ title: String) throws {
        try wait(title) { elements in
            guard let target = button(title, in: elements) else { return false }
            return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
        }
    }

    try press("即时存档")
    try press("保存")
    let snapshot = profile.appending(path: "Saves/\(hostID)/Slot 1.state")
    try wait("slot on disk") { _ in files.isReadableFile(atPath: snapshot.path) }
    try press("读取")
    try wait("snapshot load result") { $0.flatMap(labels).contains("已读取即时存档 1") }
    print("PASS the Mac player saved and reloaded slot 1 through its visible snapshot popover.")

    try press("回到游戏库")
    try press("DS 下载游玩…")
    try wait("DS Download Play sheet") { values in
        let text = values.flatMap(labels)
        return text.contains("DS 下载游玩") && text.contains { $0.contains("DS Wireless Test") }
    }
    try press("关闭")
    try wait("sheet dismissed") { elements in
        button("DS 下载游玩…", in: elements) != nil && button("关闭", in: elements) == nil
    }
    print("PASS returned to the DS library, opened the extracted game sheet with the seeded second cartridge, and dismissed it.")
}

do {
    try verify()
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}

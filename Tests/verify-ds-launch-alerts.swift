import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2 else {
    fail("Usage: verify-ds-launch-alerts.swift <application bundle>")
}
let appURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let resourceName = "HandheldStudio_StudioCoreSupport"
guard let app = Bundle(url: appURL),
      let resourceURL = app.url(forResource: resourceName, withExtension: "bundle"),
      let shared = Bundle(url: resourceURL) else {
    fail("The application is missing the shared DS launch diagnostics bundle.")
}

let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Sources/StudioCoreSupport/Resources")
let table = "DSNativeLaunchAlerts"
for language in ["zh-Hans", "en"] {
    let sourceFile = source.appending(path: "\(language).lproj/\(table).strings")
    let expected = try PropertyListSerialization.propertyList(from: Data(contentsOf: sourceFile),
                                                               options: [], format: nil)
    guard let messages = expected as? [String: String], !messages.isEmpty,
          let localizationURL = shared.url(forResource: language, withExtension: "lproj"),
          let localized = Bundle(url: localizationURL) else {
        fail("The application is missing its \(language) DS launch diagnostics.")
    }
    for (key, value) in messages where localized.localizedString(forKey: key, value: nil, table: table) != value {
        fail("The application contains an incorrect \(language) DS launch diagnostic: \(key).")
    }
    print("Verified \(messages.count) packaged DS launch diagnostics (\(language)).")
}

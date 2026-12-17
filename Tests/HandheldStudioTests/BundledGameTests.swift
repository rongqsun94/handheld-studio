import Foundation
import ModernPlatforms
import Testing
@testable import HandheldStudio

@Test @MainActor
func movingStudioRebindsItsSavedSamplesAndPreservesLibraryIdentity() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.resolvingSymlinksInPath().appending(path: "BundledGames-\(UUID())")
    defer { try? files.removeItem(at: root) }
    let paths = StudioPaths(data: root.appending(path: "Studio Data"))
    let installedSamples = root.appending(path: "New Location/Portable Studio.app/Contents/Resources/Test Games")
    try files.createDirectory(at: installedSamples, withIntermediateDirectories: true)
    try files.createDirectory(at: paths.data, withIntermediateDirectories: true)

    let newSwitch = installedSamples.appending(path: "Demo.nro")
    let newGBA = installedSamples.appending(path: "Demo.gba")
    for file in [newSwitch, newGBA] { try Data([1]).write(to: file) }
    let oldSwitch = root.appending(path: "Old Location/Renamed Studio.app/Contents/Resources/Test Games/Demo.nro")
    let oldGBA = root.appending(path: "Old Location/Handheld Studio.app/Contents/Resources/Test Games/Demo.gba")
    let external = root.appending(path: "Test Games/Demo.gba")
    let saved = [Game(id: UUID(), url: oldSwitch, platform: .switchConsole, lastPlayed: nil, bundledSample: true),
                 Game(id: UUID(), url: oldGBA, platform: .gba, lastPlayed: nil),
                 Game(id: UUID(), url: external, platform: .gba, lastPlayed: nil)]
    try JSONEncoder().encode(saved).write(to: paths.library)

    let library = Library(paths: paths, bundledSamples: installedSamples)
    #expect(library.games.map(\.id) == saved.map(\.id))
    #expect(library.games.map(\.url.path) == [newSwitch.path, newGBA.path, external.path])
    let first = try #require(library.games.first)
    try library.setSwitchEngine(.ryubing, for: first)
    try library.insertBundledSamples([newSwitch, newGBA])
    let persisted = try JSONDecoder().decode([Game].self, from: Data(contentsOf: paths.library))
    #expect(persisted.map(\.id) == saved.map(\.id))
    #expect(persisted.first?.switchEngine == .ryubing)
    #expect(persisted.map(\.url.path) == [newSwitch.path, newGBA.path, external.path])
}

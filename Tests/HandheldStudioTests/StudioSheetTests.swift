import Foundation
import Testing
@testable import HandheldStudio

@Test
func studioSheetIdentityTracksTheGameActionAndRoom() {
    let first = Game(id: UUID(), url: URL(fileURLWithPath: "/games/first.nds"), platform: .ds)
    let second = Game(id: UUID(), url: URL(fileURLWithPath: "/games/second.nds"), platform: .ds)
    var refreshed = first
    refreshed.lastPlayed = .now

    #expect(StudioSheet.game(first, action: .dsWireless).id == StudioSheet.game(refreshed, action: .dsWireless).id)
    #expect(StudioSheet.game(first, action: .dsWireless).id != StudioSheet.game(second, action: .dsWireless).id)
    #expect(StudioSheet.game(first, action: .dsWireless).id != StudioSheet.game(first, action: .dsi).id)
    #expect(StudioSheet.dsSystem().id == StudioSheet.dsSystem(issue: .missingSystemFiles).id)
    #expect(StudioSheet.switchSystem(initialEngine: .eden).id == StudioSheet.switchSystem(initialEngine: .ryubing).id)
    #expect(StudioSheet.localRoom(.switchConsole).id != StudioSheet.localRoom(.switchRyubing).id)
    #expect(StudioSheet.localRoom(.switchConsole).id != StudioSheet.switchSystem(initialEngine: .eden).id)
}

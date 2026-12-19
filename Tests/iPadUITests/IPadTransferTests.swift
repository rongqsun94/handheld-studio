import CoreGraphics
import CryptoKit
import ImageIO
import Network
import XCTest

final class IPadTransferTests: XCTestCase {
    @MainActor
    func testUploadFromLocalPageAndOpenGame() async throws {
        continueAfterFailure = false
        let fixtures = try fixtureURLs()
        let app = XCUIApplication()
        if let report = ProcessInfo.processInfo.environment["HANDHELD_UI_PERF_REPORT"] {
            app.launchEnvironment["HANDHELD_PERF_REPORT"] = report
        }
        if ProcessInfo.processInfo.environment["HANDHELD_UI_DISABLE_METAL"] == "1" {
            app.launchEnvironment["HANDHELD_METAL_DISPLAY"] = "0"
        }
        let language = ProcessInfo.processInfo.environment["HANDHELD_UI_LANGUAGE"]
        if let language {
            app.launchArguments += ["-AppleLanguages", "(\(language))"]
        }
        let (url, host, port, token) = try openUpload(in: app)

        let page = try await request(
            "GET / HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\n\r\n",
            to: url
        )
        XCTAssertTrue(page.starts(with: "HTTP/1.1 200".utf8))
        let html = String(decoding: page, as: UTF8.self)
        XCTAssertTrue(html.contains("type=\"file\""))
        let isEnglish = html.contains("<html lang=\"en\">")
        if let language, ["en", "zh-Hans"].contains(language) {
            XCTAssertTrue(html.contains("<html lang=\"\(language)\">"))
        }
        XCTAssertTrue(html.contains(isEnglish ? "<h1>Upload games</h1>" : "<h1>上传游戏</h1>"))

        let rejectedTitle = "000 Invalid CGB \(UUID().uuidString)"
        var invalidCartridge = Data(repeating: 0, count: 0x150)
        invalidCartridge[0x143] = 0xc0
        // The CGB flag is present, but the zero header checksum is invalid.
        let rejection = try await uploadResponse(invalidCartridge, named: "\(rejectedTitle).GB",
                                                 to: url, host: host, port: port, token: token)
        XCTAssertTrue(rejection.starts(with: "HTTP/1.1 422 ".utf8), String(decoding: rejection, as: UTF8.self))
        let rejectionDelimiter = try XCTUnwrap(rejection.range(of: Data("\r\n\r\n".utf8)))
        let failure = try JSONDecoder().decode([String: String].self, from: rejection[rejectionDelimiter.upperBound...])
        let expectedMessage = isEnglish
            ? "Handheld Studio could not import this game. Check that the file is complete and uses a supported platform."
            : "App 无法导入此游戏。请确认文件完整，且属于受支持的平台。"
        XCTAssertEqual(failure, ["error": expectedMessage])

        var games: [UploadedGame] = []
        for fixture in fixtures {
            games.append(try await upload(fixture, to: url, host: host, port: port, token: token))
        }
        let closeUpload = app.buttons["closeLANUpload"]
        closeUpload.tap()
        XCTAssertTrue(closeUpload.waitForNonExistence(timeout: 5))
        let rejectedGame = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", rejectedTitle)).firstMatch
        XCTAssertFalse(rejectedGame.exists)
        for (game, fixture) in zip(games, fixtures) {
            try await playAndCheckQuickSave(game, fixture: fixture, in: app)
        }
    }

    @MainActor
    func testBlockedCartridgeSaveKeepsPlayerOpenUntilRetry() async throws {
        continueAfterFailure = false
        let files = FileManager.default
        let environment = ProcessInfo.processInfo.environment
        let simulator = try XCTUnwrap(environment["HANDHELD_IPAD_SIMULATOR_DATA"], "Use Scripts/ci.sh ipad to locate the test simulator's data.")
        let template = try XCTUnwrap(fixtureURLs().first { $0.pathExtension == "gbc" })
        let name = "000 Save Retry \(UUID().uuidString.prefix(8))"
        let rom = try batteryCounterROM(bootLogoFrom: template, title: String(name.suffix(8)))
        let id = Insecure.SHA1.hash(data: rom).map { String(format: "%02x", $0) }.joined()
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        var testFolders: [URL] = []
        defer {
            app.terminate()
            for folder in testFolders { try? files.removeItem(at: folder) }
        }
        let (url, host, port, token) = try openUpload(in: app)
        let page = try await request("GET / HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\n\r\n", to: url)
        XCTAssertTrue(page.starts(with: "HTTP/1.1 200".utf8))
        let html = String(decoding: page, as: UTF8.self)
        XCTAssertTrue(html.contains("<html lang=\"en\">"))
        XCTAssertTrue(html.contains("<h1>Upload games</h1>"))
        let response = try await uploadResponse(rom, named: "\(name).gbc", to: url, host: host, port: port, token: token)
        XCTAssertTrue(response.starts(with: "HTTP/1.1 201".utf8), String(decoding: response, as: UTF8.self))
        // XCTest can reinstall the app. Find the current container by the unique, newly uploaded cartridge.
        let containers = URL(fileURLWithPath: simulator, isDirectory: true).appending(path: "Containers/Data/Application")
        let roots = try files.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)
            .map { $0.appending(path: "Library/Application Support/HandheldStudio") }
            .filter { files.fileExists(atPath: $0.appending(path: "Games/gbc/\(id)/Game.json").path) }
        XCTAssertEqual(roots.count, 1, "The test cartridge must identify exactly one app container")
        let root = try XCTUnwrap(roots.first)
        let saveFolder = root.appending(path: "Saves/gbc/\(id)")
        let battery = saveFolder.appending(path: "Game.sav")
        XCTAssertFalse(files.fileExists(atPath: saveFolder.path))
        testFolders = [root.appending(path: "Games/gbc/\(id)"), saveFolder]
        app.buttons["closeLANUpload"].tap()
        let game = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(game.waitForExistence(timeout: 5))
        game.tap()
        let back = app.buttons["returnToLibrary"]
        let screen = app.images["emulatorPrimaryScreen"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(screen.waitForExistence(timeout: 10))
        if files.fileExists(atPath: battery.path) { try files.removeItem(at: battery) }
        try files.createDirectory(at: battery, withIntermediateDirectories: false)

        let alert = app.alerts.firstMatch
        let failure = alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Your game is still open")).firstMatch
        let resume = app.buttons["resumeEmulation"]
        back.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 8))
        XCTAssertTrue(failure.label.contains("Game.sav"))
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(screen.exists)
        XCTAssertFalse(resume.exists, "The game was playing before the failed close")

        app.buttons["toggleEmulationPause"].tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        // A paused session also checkpoints. Dismiss that passive warning before testing a second exit.
        if alert.waitForExistence(timeout: 2) { alert.buttons.firstMatch.tap() }
        back.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 8))
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(screen.exists)
        XCTAssertTrue(resume.exists, "A failed close must leave a previously paused game paused")

        try files.removeItem(at: battery)
        back.tap()
        XCTAssertTrue(app.buttons["openLANUpload"].waitForExistence(timeout: 8))
        let stored = try Data(contentsOf: battery)
        XCTAssertEqual(stored.count, 8 * 1024)
        XCTAssertNotEqual(stored.prefix(2), Data([0xff, 0xff]), "The guest's counter must reach the cartridge file")
        XCTAssertFalse(alert.exists)
    }

    @MainActor
    private func openUpload(in app: XCUIApplication) throws -> (URL, String, Int, String) {
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        let guide = app.buttons["finishGuide"]
        if guide.waitForExistence(timeout: 2) { guide.tap() }
        let button = app.buttons["openLANUpload"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        app.buttons["startLANUpload"].tap()
        let address = app.staticTexts["lanUploadAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        let url = try XCTUnwrap(URL(string: address.label))
        return try (url, XCTUnwrap(url.host), XCTUnwrap(url.port), XCTUnwrap(url.fragment))
    }

    private func batteryCounterROM(bootLogoFrom source: URL, title: String) throws -> Data {
        let template = try Data(contentsOf: source)
        XCTAssertGreaterThanOrEqual(template.count, 0x150)
        var rom = Data(repeating: 0, count: 32 * 1024)
        rom.replaceSubrange(0x100..<0x104, with: [0x00, 0xc3, 0x50, 0x01]) // NOP, JP $0150
        rom.replaceSubrange(0x104..<0x134, with: template[0x104..<0x134]) // Standard boot logo
        rom.replaceSubrange(0x134..<0x134 + title.utf8.count, with: title.utf8)
        rom[0x143] = 0x80 // Game Boy Color
        rom[0x147] = 0x03 // MBC1 with battery SRAM
        rom[0x149] = 0x02 // 8 KiB of SRAM
        rom[0x14d] = rom[0x134..<0x14d].reduce(UInt8(0)) { $0 &- $1 &- 1 }
        let code: [UInt8] = [
            0xf3, 0x3e, 0x0a, 0xea, 0x00, 0x00, 0x21, 0x00, 0xa0, // Enable SRAM and select $A000.
            0xf0, 0x44, 0xfe, 0x90, 0x20, 0xfa,                   // Wait for scanline 144.
            0x34, 0x20, 0x03, 0x23, 0x34, 0x2b,                   // Increment a 16-bit SRAM counter.
            0xf0, 0x44, 0xfe, 0x90, 0x28, 0xfa, 0x18, 0xec        // Wait for a new frame, then repeat.
        ]
        rom.replaceSubrange(0x150..<(0x150 + code.count), with: code)
        return rom
    }

    private func fixtureURLs() throws -> [URL] {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["HANDHELD_IPAD_FIXTURES"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            let supportedExtensions = ["gb", "gbc", "gba", "nds"]
            let fixtures = try FileManager.default.contentsOfDirectory(at: folder,
                                                                        includingPropertiesForKeys: [.isRegularFileKey],
                                                                        options: .skipsHiddenFiles)
                .filter { supportedExtensions.contains($0.pathExtension.lowercased()) &&
                    (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            _ = try XCTUnwrap(fixtures.first, "No GB, GBC, GBA or DS ROMs found in HANDHELD_IPAD_FIXTURES.")
            return fixtures
        }
        if let path = environment["HANDHELD_IPAD_FIXTURE"] {
            return [URL(fileURLWithPath: path)]
        }
        throw XCTSkip("Set HANDHELD_IPAD_FIXTURES to a directory of open-source ROMs, or HANDHELD_IPAD_FIXTURE to one ROM.")
    }

    @MainActor
    private func upload(_ fixture: URL, to url: URL, host: String, port: Int, token: String) async throws -> UploadedGame {
        let rom = try Data(contentsOf: fixture, options: .mappedIfSafe)
        let response = try await uploadResponse(rom, named: fixture.lastPathComponent,
                                                 to: url, host: host, port: port, token: token)
        XCTAssertTrue(response.starts(with: "HTTP/1.1 201".utf8), String(decoding: response, as: UTF8.self))
        let delimiter = try XCTUnwrap(response.range(of: Data("\r\n\r\n".utf8)))
        let game = try JSONDecoder().decode(UploadedGame.self, from: response[delimiter.upperBound...])
        switch fixture.pathExtension.lowercased() {
        case "gb":
            let color = rom.count > 0x143 && (rom[0x143] == 0x80 || rom[0x143] == 0xc0)
            XCTAssertEqual(game.platform, color ? "Game Boy Color" : "Game Boy")
        case "gbc": XCTAssertEqual(game.platform, "Game Boy Color")
        case "gba": XCTAssertEqual(game.platform, "Game Boy Advance")
        case "nds": XCTAssertEqual(game.platform, "Nintendo DS")
        default: break
        }
        return game
    }

    @MainActor
    private func uploadResponse(_ rom: Data, named filename: String, to url: URL,
                                host: String, port: Int, token: String) async throws -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")
        let name = try XCTUnwrap(filename.addingPercentEncoding(withAllowedCharacters: allowed))
        let headers = [
            "POST /upload HTTP/1.1",
            "Host: \(host):\(port)",
            "Connection: close",
            "Content-Type: application/octet-stream",
            "Content-Length: \(rom.count)",
            "X-Handheld-Token: \(token)",
            "X-Handheld-Filename: \(name)",
        ].joined(separator: "\r\n") + "\r\n\r\n"
        return try await request(headers, body: rom, to: url)
    }

    @MainActor
    private func playAndCheckQuickSave(_ uploaded: UploadedGame, fixture: URL, in app: XCUIApplication) async throws {
        let game = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", uploaded.title)).firstMatch
        XCTAssertTrue(game.waitForExistence(timeout: 5))
        game.tap()
        XCTAssertTrue(app.buttons["returnToLibrary"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["emulatorPrimaryScreen"].waitForExistence(timeout: 10))
        if uploaded.platform == "Game Boy Advance" {
            await checkDisplayFilters(in: app)
        }
        if uploaded.platform == "Nintendo DS" {
            await checkDSLayoutAndControls(in: app)
            XCUIDevice.shared.press(.home)
            app.activate()
            let resume = app.buttons["resumeEmulation"]
            XCTAssertTrue(resume.waitForExistence(timeout: 5))
            resume.tap()
            XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
        }

        let menu = app.buttons["playMenu"]
        let verifiesAnExistingSave = ProcessInfo.processInfo.environment["HANDHELD_VERIFY_EXISTING_SAVES"] == "1"
        if verifiesAnExistingSave {
            menu.tap()
            let existing = app.buttons["readQuickSave"]
            XCTAssertTrue(existing.isEnabled, "\(uploaded.title) should recognize the existing quick save")
            existing.tap()
            XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        }
        menu.tap()
        let write = app.buttons["writeQuickSave"]
        XCTAssertTrue(write.isEnabled, "\(uploaded.title) should finish reading before writing the new quick save")
        switch ProcessInfo.processInfo.environment["HANDHELD_UI_LANGUAGE"] {
        case "en": XCTAssertEqual(write.label, "Save State")
        case "zh-Hans": XCTAssertEqual(write.label, "写入即时存档")
        default: break
        }
        if verifiesAnExistingSave { print("Restored existing iPad quick save for \(uploaded.title)") }
        write.tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        let savedTouch = uploaded.platform == "Nintendo DS" ? try savedDSTouchPreview(for: fixture) : nil
        let cheatTitle = uploaded.title == "dmg-acid2" ? "QA \(UUID().uuidString.prefix(8))" : nil
        if let cheatTitle {
            openCheats(in: app)
            let name = app.textFields["cheatName"]
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.tap()
            name.typeText(cheatTitle)
            let code = app.textFields["cheatCode"]
            XCTAssertTrue(code.waitForExistence(timeout: 5))
            // The multiline field exposes its scroll area below the first editable line.
            code.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.22)).tap()
            code.typeText("01A500C1")
            app.buttons["addCheat"].tap()
            XCTAssertTrue(cheatSwitch(titled: cheatTitle, in: app).waitForExistence(timeout: 5))
            app.buttons["closeCheatList"].tap()
        }
        app.buttons["returnToLibrary"].tap()
        XCTAssertTrue(game.waitForExistence(timeout: 5))
        game.tap()
        guard menu.waitForExistence(timeout: 10) else {
            let message = app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
            XCTFail("Could not reopen \(uploaded.title) after saving: \(message)")
            return
        }
        let pauseForLoad = uploaded.platform == "Game Boy Advance" || uploaded.platform == "Nintendo DS"
        let resume = app.buttons["resumeEmulation"]
        if pauseForLoad {
            XCTAssertTrue(app.images["emulatorPrimaryScreen"].waitForExistence(timeout: 10))
            app.buttons["toggleEmulationPause"].tap()
            XCTAssertTrue(resume.waitForExistence(timeout: 5))
        }
        menu.tap()
        let load = app.buttons["readQuickSave"]
        XCTAssertTrue(load.isEnabled)
        load.tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        if pauseForLoad {
            XCTAssertTrue(resume.exists)
            let upper = app.images["emulatorPrimaryScreen"]
            XCTAssertTrue(upper.waitForExistence(timeout: 5))
            if uploaded.platform == "Nintendo DS" {
                let lower = app.images["emulatorTouchScreen"]
                XCTAssertTrue(lower.waitForExistence(timeout: 5))
                let expectedTouch = try XCTUnwrap(savedTouch)
                await verifyScreenPixels(upper)
                await verifySavedTouchPixels(lower, expected: expectedTouch)
                if ProcessInfo.processInfo.environment["HANDHELD_UI_DISABLE_METAL"] == "1" {
                    defer { XCUIDevice.shared.orientation = .portrait }
                    XCUIDevice.shared.orientation = .landscapeLeft
                    await verifySideBySide(upper, lower)
                    await verifyScreenPixels(upper)
                    await verifySavedTouchPixels(lower, expected: expectedTouch)
                    XCTAssertTrue(resume.exists)

                    resume.tap()
                    XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
                    menu.tap()
                    app.buttons["readQuickSave"].tap()
                    app.buttons["toggleEmulationPause"].tap()
                    XCTAssertTrue(resume.waitForExistence(timeout: 5))
                    XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
                    await verifyScreenPixels(upper)
                    await verifySavedTouchPixels(lower, expected: expectedTouch)
                }
            }
        }
        if let cheatTitle {
            openCheats(in: app)
            let entry = cheatSwitch(titled: cheatTitle, in: app)
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.swipeLeft()
            let delete = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@",
                                                          "deleteCheat", ["Delete", "删除"])).firstMatch
            delete.tap()
            XCTAssertTrue(entry.waitForNonExistence(timeout: 5))
            app.buttons["closeCheatList"].tap()
        }
        app.buttons["returnToLibrary"].tap()
        XCTAssertTrue(game.waitForExistence(timeout: 5))
    }

    @MainActor
    private func openCheats(in app: XCUIApplication) {
        app.buttons["playMenu"].tap()
        let cheats = app.buttons["openCheatList"]
        XCTAssertTrue(cheats.waitForExistence(timeout: 5))
        cheats.tap()
    }

    @MainActor
    private func cheatSwitch(titled title: String, in app: XCUIApplication) -> XCUIElement {
        app.switches.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    @MainActor
    private func checkDisplayFilters(in app: XCUIApplication) async {
        let screen = app.images["emulatorPrimaryScreen"]
        app.buttons["toggleEmulationPause"].tap()
        let resume = app.buttons["resumeEmulation"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))

        selectDisplayFilter("sharp", in: app)
        let sharp = screen.screenshot().pngRepresentation
        selectDisplayFilter("lcd", in: app)
        await verifyDisplayFilterPixels(screen, comparedWith: sharp, shouldMatch: false)
        selectDisplayFilter("smooth", in: app)
        selectDisplayFilter("sharp", in: app)
        await verifyDisplayFilterPixels(screen, comparedWith: sharp, shouldMatch: true)

        resume.tap()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func selectDisplayFilter(_ filter: String, in app: XCUIApplication) {
        app.buttons["playMenu"].tap()
        let options = app.buttons["displayFilterOptions"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let option = app.buttons["player.displayFilter.\(filter)"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        if filter == "sharp", let language = ProcessInfo.processInfo.environment["HANDHELD_UI_LANGUAGE"] {
            XCTAssertEqual(option.label, language == "en" ? "Sharp Pixels" : "原像素")
        }
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func verifyDisplayFilterPixels(_ screen: XCUIElement, comparedWith original: Data, shouldMatch: Bool) async {
        for _ in 0..<6 {
            if (screen.screenshot().pngRepresentation == original) == shouldMatch { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
        XCTFail("The paused picture did not update to the selected display filter.")
    }

    @MainActor
    private func checkDSLayoutAndControls(in app: XCUIApplication) async {
        let upper = app.images["emulatorPrimaryScreen"]
        let lower = app.images["emulatorTouchScreen"]
        XCTAssertTrue(lower.waitForExistence(timeout: 5))
        XCTAssertLessThan(upper.frame.midY, lower.frame.midY)
        defer { XCUIDevice.shared.orientation = .portrait }

        let controls = app.descendants(matching: .any)["touchControls"].firstMatch
        openTouchControls(in: app)
        app.buttons["touchControlsVisible"].tap()
        XCTAssertTrue(controls.waitForExistence(timeout: 5))

        XCUIDevice.shared.orientation = .landscapeLeft
        await verifySideBySide(upper, lower)
        let withControls = upper.frame.width

        openTouchControls(in: app)
        app.buttons["touchControlsHidden"].tap()
        XCTAssertTrue(controls.waitForNonExistence(timeout: 5))
        XCTAssertLessThan(upper.frame.midX, lower.frame.midX)
        XCTAssertGreaterThanOrEqual(upper.frame.width, withControls - 2)

        XCUIDevice.shared.orientation = .landscapeRight
        await verifySideBySide(upper, lower)
        await verifyScreenPixels(upper)
        await verifyScreenPixels(lower)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "DS landscape with touch controls hidden"
        preview.lifetime = .keepAlways
        add(preview)
        openTouchControls(in: app)
        let automatic = app.buttons["touchControlsAutomatic"]
        let connected = automatic.label.contains("键盘已连接") || automatic.label.contains("Keyboard Connected")
        print("Hardware keyboard reported by simulator: \(connected)")
        automatic.tap()
        if connected {
            XCTAssertTrue(controls.waitForNonExistence(timeout: 5))
        } else {
            XCTAssertTrue(controls.waitForExistence(timeout: 5))
        }
    }

    @MainActor
    private func verifySideBySide(_ upper: XCUIElement, _ lower: XCUIElement) async {
        for _ in 0..<20 {
            let top = upper.frame
            let touch = lower.frame
            if !top.isEmpty, !touch.isEmpty, top.midX < touch.midX, abs(top.midY - touch.midY) <= 2 { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
        XCTFail("DS screens should be side by side after rotation. Upper: \(upper.frame), lower: \(lower.frame)")
    }

    @MainActor
    private func verifyScreenPixels(_ screen: XCUIElement) async {
        for _ in 0..<6 {
            if let image = screen.screenshot().image.cgImage, hasGamePixels(image) { return }
            try? await Task.sleep(for: .milliseconds(150))
        }
        XCTFail("\(screen.identifier) did not display the DS sample's picture")
    }

    private func savedDSTouchPreview(for fixture: URL) throws -> CGImage {
        let environment = ProcessInfo.processInfo.environment
        let simulator = try XCTUnwrap(environment["HANDHELD_IPAD_SIMULATOR_DATA"], "Use Scripts/ci.sh ipad to locate the save.")
        let containers = URL(fileURLWithPath: simulator, isDirectory: true).appending(path: "Containers/Data/Application")
        let bytes = try Data(contentsOf: fixture, options: .mappedIfSafe)
        let id = Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let saves = try FileManager.default.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil)
            .map { $0.appending(path: "Library/Application Support/HandheldStudio/Saves/nds/\(id)/Quick Save.plist") }
            .compactMap { url -> (url: URL, modified: Date)? in
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                else { return nil }
                return (url, date)
            }
        let url = try XCTUnwrap(saves.max { $0.modified < $1.modified }?.url, "The DS quick save was not written.")
        struct QuickSave: Decodable { let preview: Data }
        let save = try PropertyListDecoder().decode(QuickSave.self, from: Data(contentsOf: url))
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(save.preview as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        let paneHeight = image.height / 2
        XCTAssertEqual(image.height, paneHeight * 2)
        return try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: paneHeight, width: image.width, height: paneHeight)))
    }

    @MainActor
    private func verifySavedTouchPixels(_ screen: XCUIElement, expected: CGImage) async {
        guard let expectedSamples = interiorPixels(of: expected) else {
            XCTFail("Could not sample the saved DS touch screen.")
            return
        }
        let visibleSamples = expectedSamples.indices.filter {
            let pixel = expectedSamples[$0]
            return max(pixel.x, pixel.y, pixel.z) >= 40
        }
        guard visibleSamples.count >= expectedSamples.count / 8 else {
            XCTFail("The saved DS touch screen has too little visible content for this pixel comparison.")
            return
        }

        for _ in 0..<6 {
            if screen.exists, let screenshot = screen.screenshot().image.cgImage,
               let observedSamples = interiorPixels(of: screenshot) {
                let matching = visibleSamples.filter { index in
                    let reference = expectedSamples[index]
                    let observed = observedSamples[index]
                    // The pause overlay darkens the panes and may cover part of the image.
                    let brightness = max(observed.x, observed.y, observed.z) / max(reference.x, reference.y, reference.z)
                    let difference = observed - reference * brightness
                    return (0.27...1.15).contains(brightness) &&
                        max(abs(difference.x), abs(difference.y), abs(difference.z)) <= 20
                }.count
                if matching * 4 >= visibleSamples.count * 3 { return }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        XCTFail("The paused DS touch screen did not match the saved pane's visible pixels.")
    }

    private func hasGamePixels(_ image: CGImage) -> Bool {
        guard let pixels = interiorPixels(of: image) else { return false }
        let colors = Set(pixels.compactMap { pixel -> UInt16? in
            let red = UInt16(pixel.x) >> 4
            let green = UInt16(pixel.y) >> 4
            let blue = UInt16(pixel.z) >> 4
            return max(red, green, blue) > 1 ? red << 8 | green << 4 | blue : nil
        })
        return colors.count >= 3
    }

    private func interiorPixels(of image: CGImage) -> [SIMD3<Double>]? {
        let dimension = 24
        let rowBytes = dimension * 4
        guard let context = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: dimension, height: dimension))
        var samples: [SIMD3<Double>] = []
        for y in 2..<(dimension - 2) {
            for x in 2..<(dimension - 2) {
                let offset = y * rowBytes + x * 4
                samples.append(SIMD3(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2])))
            }
        }
        return samples
    }

    @MainActor
    private func openTouchControls(in app: XCUIApplication) {
        app.buttons["playMenu"].tap()
        app.buttons["touchControlsOptions"].tap()
    }

    private struct UploadedGame: Decodable {
        let title: String
        let platform: String
    }

    @MainActor
    private func request(_ headers: String, body: Data = Data(), to url: URL) async throws -> Data {
        let host = try XCTUnwrap(url.host)
        let port = try XCTUnwrap(url.port.flatMap(UInt16.init(exactly:)).flatMap(NWEndpoint.Port.init(rawValue:)))
        let request = Exchange(host: .init(host), port: port)
        return try await request.send(Data(headers.utf8) + body)
    }
}

/// A raw local socket exercises the same HTTP exchange as the browser without a runner ATS exception.
private final class Exchange: @unchecked Sendable {
    private let queue = DispatchQueue(label: "IPadTransferTests.http")
    private let connection: NWConnection
    private var continuation: CheckedContinuation<Data, any Error>?
    private var response = Data()

    init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        connection = NWConnection(host: host, port: port, using: .tcp)
    }

    func send(_ bytes: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                self.continuation = continuation
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
                            guard let self else { return }
                            if let error { finish(.failure(error)) } else { receive() }
                        })
                    case .failed(let error): finish(.failure(error))
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 30) { [weak self] in
                    self?.finish(.failure(URLError(.timedOut)))
                }
            }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, finished, error in
            guard let self else { return }
            if let data { response.append(data) }
            if let error {
                finish(.failure(error))
            } else if response.count > 128 * 1024 {
                finish(.failure(URLError(.dataLengthExceedsMaximum)))
            } else if finished {
                finish(.success(response))
            } else {
                receive()
            }
        }
    }

    private func finish(_ result: Result<Data, any Error>) {
        guard let pending = continuation else { return }
        continuation = nil
        connection.cancel()
        pending.resume(with: result)
    }
}

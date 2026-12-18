import Network
import XCTest

final class IPadTransferTests: XCTestCase {
    @MainActor
    func testUploadFromLocalPageAndOpenGame() async throws {
        let fixtures = try fixtureURLs()
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        let guide = app.buttons["finishGuide"]
        if guide.waitForExistence(timeout: 2) { guide.tap() }
        let openUpload = app.buttons["openLANUpload"]
        XCTAssertTrue(openUpload.waitForExistence(timeout: 5))
        openUpload.tap()
        app.buttons["startLANUpload"].tap()
        let address = app.staticTexts["lanUploadAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        let url = try XCTUnwrap(URL(string: address.label))
        let token = try XCTUnwrap(url.fragment)
        let host = try XCTUnwrap(url.host)
        let port = try XCTUnwrap(url.port)

        let page = try await request(
            "GET / HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\n\r\n",
            to: url
        )
        XCTAssertTrue(page.starts(with: "HTTP/1.1 200".utf8))
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("type=\"file\""))

        var games: [UploadedGame] = []
        for fixture in fixtures {
            games.append(try await upload(fixture, to: url, host: host, port: port, token: token))
        }
        app.buttons["closeLANUpload"].tap()
        for game in games {
            await playAndCheckQuickSave(game, in: app)
        }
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
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")
        let name = try XCTUnwrap(fixture.lastPathComponent.addingPercentEncoding(withAllowedCharacters: allowed))
        let headers = [
            "POST /upload HTTP/1.1",
            "Host: \(host):\(port)",
            "Connection: close",
            "Content-Type: application/octet-stream",
            "Content-Length: \(rom.count)",
            "X-Handheld-Token: \(token)",
            "X-Handheld-Filename: \(name)",
        ].joined(separator: "\r\n") + "\r\n\r\n"
        let response = try await request(headers, body: rom, to: url)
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
    private func playAndCheckQuickSave(_ uploaded: UploadedGame, in app: XCUIApplication) async {
        let game = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", uploaded.title)).firstMatch
        XCTAssertTrue(game.waitForExistence(timeout: 5))
        game.tap()
        XCTAssertTrue(app.buttons["returnToLibrary"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["emulatorPrimaryScreen"].waitForExistence(timeout: 10))
        if uploaded.platform == "Nintendo DS" {
            await checkDSLayoutAndControls(in: app)
        }

        let menu = app.buttons["playMenu"]
        menu.tap()
        app.buttons["writeQuickSave"].tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        app.buttons["returnToLibrary"].tap()
        XCTAssertTrue(game.waitForExistence(timeout: 5))
        game.tap()
        guard menu.waitForExistence(timeout: 10) else {
            let message = app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
            XCTFail("Could not reopen \(uploaded.title) after saving: \(message)")
            return
        }
        menu.tap()
        let load = app.buttons["readQuickSave"]
        XCTAssertTrue(load.isEnabled)
        load.tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 1))
        app.buttons["returnToLibrary"].tap()
        XCTAssertTrue(game.waitForExistence(timeout: 5))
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
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "DS landscape with touch controls hidden"
        preview.lifetime = .keepAlways
        add(preview)
        openTouchControls(in: app)
        let automatic = app.buttons["touchControlsAutomatic"]
        let connected = automatic.label.contains("键盘已连接")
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

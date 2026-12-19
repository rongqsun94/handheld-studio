import Combine
import RetroBridge

@MainActor
final class GameBoyPrinterController: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var pages: [GameBoyPrint] = []

    private var paper = GameBoyPrinterPaper()

    // The caller publishes the connection once the candidate session's startup checks succeed.
    nonisolated static func connectForLaunch(in session: MacCoreSession) throws {
        guard session.access({ rb_set_game_boy_printer($0, true) }) else {
            throw StudioError("当前 SameBoy 内核不支持 Game Boy 打印机。")
        }
    }

    func beginSession(connected: Bool) {
        isConnected = connected
    }

    func completeConnectionChange(_ connected: Bool, succeeded: Bool) throws {
        guard succeeded else {
            throw StudioError("无法更改打印机连接。")
        }
        paper.finishPage()
        isConnected = connected
    }


    func accept(_ strips: [MacCoreSession.PrinterStrip], onInvalidImage: () -> Void) {
        guard isConnected else { return }
        for strip in strips {
            if let updated = paper.append(strip.rows, top: strip.top, bottom: strip.bottom, to: pages) {
                pages = updated
            } else {
                onInvalidImage()
            }
        }
    }

    func endSession() {
        isConnected = false
        pages = []
        paper.finishPage()
    }
}

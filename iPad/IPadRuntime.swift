import AVFoundation
import Combine
import CoreGraphics
import CryptoKit
import Foundation
import GameController
import RetroBridge
import ROMCatalog
import StudioCoreSupport

enum IPadButton: Int, CaseIterable {
    // libretro's joypad port order, shared with the physical controller mapping.
    case b, y, select, start, up, down, left, right, a, x, l, r
}

struct IPadVideoFrame {
    let top: CGImage
    let touch: CGImage?
}

@MainActor
final class IPadVideoFeed: ObservableObject {
    @Published fileprivate(set) var frame: IPadVideoFrame?
}

struct IPadCheat: Codable, Identifiable {
    var id = UUID()
    let title: String
    let code: String
    var enabled: Bool
}

@MainActor
final class IPadRuntime: ObservableObject {
    @Published private(set) var game: IPadGame?
    @Published private(set) var isPaused = false
    @Published private(set) var hasSaveState = false
    @Published private(set) var supportsCheats = false
    @Published private(set) var hasHardwareKeyboard = false
    @Published private(set) var cheats: [IPadCheat] = []
    @Published var saveError: String?
    @Published var volume = 1.0 {
        didSet {
            audio.volume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "PlayerVolume")
        }
    }

    let video = IPadVideoFeed()
    private let audio = AudioOutput()
    private var session: OpaquePointer?
    private var timer: Timer?
    private var saveFolder: URL?
    private var configurationID = ""
    private var sequence: UInt64?
    private var lastWrite = Date.distantPast
    private var cachedMemory: [String: Data] = [:]
    private var heldButtons: UInt16 = 0
    private var touchX: Int16 = 0
    private var touchY: Int16 = 0
    private var touchDown = false
    private var sampleRate: Double = 0
    private static let maxStateSize = 64 * 1024 * 1024
    private static let keyboardBindings: [(GCKeyCode, IPadButton)] = [
        (.upArrow, .up), (.downArrow, .down), (.leftArrow, .left), (.rightArrow, .right),
        (.keyX, .a), (.keyZ, .b), (.keyA, .x), (.keyS, .y),
        (.keyQ, .l), (.keyW, .r), (.returnOrEnter, .start), (.keypadEnter, .start), (.rightShift, .select),
    ]
    private static let shortcutModifiers: [GCKeyCode] = [
        .leftGUI, .rightGUI, .leftControl, .rightControl, .leftAlt, .rightAlt,
    ]

    private struct QuickSave: Codable {
        let configurationID: String
        let data: Data
    }

    init() {
        if let stored = UserDefaults.standard.object(forKey: "PlayerVolume") as? Double {
            volume = min(1, max(0, stored))
        }
        audio.volume = Float(volume)
    }

    func start(_ game: IPadGame, in library: IPadLibrary) throws {
        guard session == nil else { throw IPadStudioError("请先关闭当前游戏。") }
        let folder = library.saveFolder(for: game)
        let rom = library.romURL(for: game)
        let coreName = game.platform == .nds ? "MelonDS" : "MGBA"
        guard let frameworks = Bundle.main.privateFrameworksURL else { throw missingCore(coreName) }
        let framework = frameworks.appending(path: "\(coreName).framework", directoryHint: .isDirectory)
        guard let bundle = Bundle(url: framework), let core = bundle.executableURL,
              FileManager.default.isReadableFile(atPath: core.path),
              let coreID = bundle.object(forInfoDictionaryKey: "HandheldCoreBuildID") as? String else {
            throw missingCore(coreName)
        }
        let (system, systemID) = try makeSystemFolder(in: folder, game: game, library: library)
        let id = "\(game.id)/\(coreID)/\(systemID)"

        var diagnostic = [CChar](repeating: 0, count: 1024)
        let newSession: OpaquePointer?
        if game.platform == .nds {
            newSession = rb_create_ds(core.path, rom.path, nil, nil, system.path, folder.path, true,
                                      &diagnostic, diagnostic.count)
        } else {
            newSession = rb_create(core.path, rom.path, system.path, folder.path, &diagnostic, diagnostic.count)
        }
        guard let newSession else {
            let detail = String(cString: diagnostic)
            let help = game.platform == .nds && (detail.localizedCaseInsensitiveContains("secure area") ||
                                                 detail.localizedCaseInsensitiveContains("bios"))
                ? "\n可在游戏库的「DS 系统资料」中导入自己的 BIOS 和固件备份。" : ""
            throw IPadStudioError(detail.isEmpty ? "无法启动游戏。\(help)" : detail + help)
        }

        do {
            cachedMemory = try restoreBattery(newSession, in: folder, platform: game.platform)
        } catch {
            rb_destroy(newSession)
            throw error
        }
        let rate = rb_audio(newSession).sampleRate
        session = newSession
        saveFolder = folder
        configurationID = id
        self.game = game
        if game.platform == .nds { _ = rb_set_ds_host_clock(newSession, true) }
        isPaused = false
        saveError = nil
        hasSaveState = FileManager.default.isReadableFile(atPath: folder.appending(path: "Quick Save.plist").path)
        supportsCheats = rb_cheats_supported(newSession)
        cheats = []
        if supportsCheats, let bytes = try? Data(contentsOf: folder.appending(path: "Cheats.json")),
           let previous = try? JSONDecoder().decode([IPadCheat].self, from: bytes), apply(previous, to: newSession) {
            cheats = previous
        }

        sampleRate = rate
        lastWrite = .now
        startAudio()
        beginFrames()
    }

    func pause() {
        guard session != nil, !isPaused else { return }
        isPaused = true
        timer?.invalidate()
        timer = nil
        heldButtons = 0
        endTouch()
        audio.stop()
        checkpointBattery()
    }

    func resume() {
        guard session != nil, isPaused else { return }
        isPaused = false
        startAudio()
        beginFrames()
    }

    func stop() {
        guard let session else { return }
        if isPaused { checkpointBattery() } else { pause() }
        rb_destroy(session)
        self.session = nil
        saveFolder = nil
        cachedMemory.removeAll()
        game = nil
        supportsCheats = false
        cheats = []
        hasSaveState = false
        sequence = nil
        video.frame = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setButton(_ button: IPadButton, pressed: Bool) {
        let mask = UInt16(1) << button.rawValue
        if pressed && !isPaused {
            heldButtons |= mask
        } else {
            heldButtons &= ~mask
        }
    }

    func refreshKeyboardConnection() {
        updateKeyboardConnection(GCKeyboard.coalesced != nil)
    }

    private func updateKeyboardConnection(_ connected: Bool) {
        if hasHardwareKeyboard != connected { hasHardwareKeyboard = connected }
    }

    private func keyboardButtons(from input: GCKeyboardInput?) -> UInt16 {
        guard let input, input.isAnyKeyPressed,
              !Self.shortcutModifiers.contains(where: { input.button(forKeyCode: $0)?.isPressed == true })
        else { return 0 }
        var buttons: UInt16 = 0
        for (key, button) in Self.keyboardBindings where input.button(forKeyCode: key)?.isPressed == true {
            buttons |= UInt16(1) << button.rawValue
        }
        return buttons
    }

    func setTouch(x: Double, y: Double) {
        guard game?.platform == .nds, !isPaused, x.isFinite, y.isFinite else { return }
        // The stacked video uses the lower half of the libretro pointer space for the stylus.
        touchX = Int16((min(1, max(0, x)) * 2 - 1) * 32764)
        touchY = Int16(50 + min(1, max(0, y)) * 32714)
        touchDown = true
    }

    func endTouch() {
        touchDown = false
    }

    func saveState() throws {
        guard let session, let saveFolder else { throw IPadStudioError("请先启动游戏。") }
        let count = rb_state_size(session)
        guard count > 0, count <= Self.maxStateSize else { throw IPadStudioError("这个游戏暂时无法创建即时存档。") }
        var bytes = Data(count: count)
        guard bytes.withUnsafeMutableBytes({ rb_save_state(session, $0.baseAddress, count) }) else {
            throw IPadStudioError("模拟器未能创建即时存档。")
        }
        let save = QuickSave(configurationID: configurationID, data: bytes)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(save).write(to: saveFolder.appending(path: "Quick Save.plist"), options: .atomic)
        hasSaveState = true
    }

    func loadState() throws {
        guard let session, let saveFolder else { throw IPadStudioError("请先启动游戏。") }
        let url = saveFolder.appending(path: "Quick Save.plist")
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.maxStateSize + 4096 else { throw IPadStudioError("即时存档无效。") }
        let save = try PropertyListDecoder().decode(QuickSave.self, from: Data(contentsOf: url))
        guard save.configurationID == configurationID else {
            throw IPadStudioError("即时存档需要相同的游戏、核心版本和系统资料。")
        }
        guard save.data.withUnsafeBytes({ rb_load_state(session, $0.baseAddress, $0.count) }) else {
            throw IPadStudioError("模拟器未能读取即时存档。")
        }
        audio.clear()
        updateVideo(session, force: true)
    }

    func addCheat(title: String, code: String) throws {
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let session, cleaned.utf8.count <= 4096,
              cleaned.withCString({ rb_cheat_code_is_valid(session, $0) }) else {
            throw IPadStudioError("这个金手指代码的格式无效。")
        }
        guard cheats.count < 256 else { throw IPadStudioError("这款游戏已保存 256 条金手指。") }
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try updateCheats(cheats + [IPadCheat(title: label.isEmpty ? "金手指" : label, code: cleaned, enabled: true)])
    }

    func setCheat(id: UUID, enabled: Bool) throws {
        guard let index = cheats.firstIndex(where: { $0.id == id }) else { return }
        var updated = cheats
        updated[index].enabled = enabled
        try updateCheats(updated)
    }

    func removeCheat(id: UUID) throws {
        try updateCheats(cheats.filter { $0.id != id })
    }

    private func updateCheats(_ updated: [IPadCheat]) throws {
        guard let session, let folder = saveFolder, supportsCheats else {
            throw IPadStudioError("当前游戏暂时不支持金手指。")
        }
        do {
            guard apply(updated, to: session) else { throw IPadStudioError("模拟器未能应用金手指。") }
            try JSONEncoder().encode(updated).write(to: folder.appending(path: "Cheats.json"), options: .atomic)
            cheats = updated
        } catch {
            _ = apply(cheats, to: session)
            throw error
        }
    }

    private func apply(_ cheats: [IPadCheat], to session: OpaquePointer) -> Bool {
        guard rb_clear_cheats(session) else { return false }
        for (index, cheat) in cheats.filter(\.enabled).enumerated() {
            guard cheat.code.withCString({ rb_set_cheat(session, UInt32(index), true, $0) }) else { return false }
        }
        return true
    }

    private func makeSystemFolder(in folder: URL, game: IPadGame, library: IPadLibrary) throws -> (URL, String) {
        let external = DSSystemImages(folder: library.dsSystemFolder)
        let images = game.platform == .nds && external.isComplete ? try external.readAvailable() : [:]
        var hash = SHA256()
        for kind in DSSystemImages.Kind.allCases {
            if let bytes = images[kind] { hash.update(data: bytes) }
        }
        let id = images.isEmpty ? "built-in" : hash.finalize().map { String(format: "%02x", $0) }.joined()
        // Keep native dumps intact. melonDS may update its working firmware on exit.
        let system = folder.appending(path: "System/\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        for (kind, bytes) in images {
            let url = system.appending(path: kind.rawValue)
            if !FileManager.default.fileExists(atPath: url.path) { try bytes.write(to: url, options: .atomic) }
        }
        return (system, id)
    }

    private func missingCore(_ name: String) -> IPadStudioError {
        IPadStudioError("安装包缺少 \(name) 模拟核心。请重新构建并安装 Handheld Studio。")
    }

    private func startAudio() {
        guard sampleRate > 0 else { return }
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, options: .mixWithOthers)
            try audioSession.setActive(true)
            try audio.start(sampleRate: sampleRate)
            audio.volume = Float(volume)
        } catch {
            saveError = "无法播放声音。\(error.localizedDescription)"
        }
    }

    private func beginFrames() {
        guard let session else { return }
        let fps = rb_fps(session)
        let interval = fps > 0 && fps.isFinite ? 1 / fps : 1 / 60.0
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.001
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let session, !isPaused else { return }
        let controller = GCController.controllers().lazy.compactMap(\.extendedGamepad).first
        let keyboard = GCKeyboard.coalesced
        updateKeyboardConnection(keyboard != nil)
        let buttons = heldButtons | RetroMedia.buttons(from: controller) | keyboardButtons(from: keyboard?.keyboardInput)
        rb_set_input(session, buttons, touchX, touchY, touchDown)
        guard rb_run(session) else {
            let detail = rb_error(session).map { String(cString: $0) } ?? "游戏已停止运行。"
            pause()
            saveError = detail
            return
        }
        let chunk = rb_audio(session)
        if let samples = chunk.samples, chunk.frames > 0 { audio.enqueue(samples, frames: chunk.frames) }
        updateVideo(session)
        if Date().timeIntervalSince(lastWrite) >= 4 { checkpointBattery() }
    }

    private func updateVideo(_ session: OpaquePointer, force: Bool = false) {
        let raw = rb_frame(session)
        guard force || sequence != raw.sequence, let image = RetroMedia.image(from: raw) else { return }
        sequence = raw.sequence
        if game?.platform == .nds, let screens = RetroMedia.stackedDSScreens(image) {
            video.frame = IPadVideoFrame(top: screens.top, touch: screens.touch)
        } else {
            video.frame = IPadVideoFrame(top: image, touch: nil)
        }
    }

    private func restoreBattery(_ session: OpaquePointer, in folder: URL, platform: ROMPlatform) throws -> [String: Data] {
        var loaded: [String: Data] = [:]
        for (id, name) in memoryFiles {
            let url = folder.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let bytes = try readBatteryFile(url)
            let size = rb_memory_size(session, id)
            let gba = platform == .gba && id == 0
            guard let normalized = ClassicBattery.normalize(bytes, isGameBoyAdvance: gba, expectedSize: size),
                  normalized.withUnsafeBytes({ rb_write_memory(session, id, $0.baseAddress, $0.count) }) else {
                throw IPadStudioError("游戏内存档 \(name) 与当前核心不兼容，已保留原文件。")
            }
            loaded[name] = bytes
        }
        if platform == .gba {
            let url = folder.appending(path: "GBA Clock")
            if FileManager.default.fileExists(atPath: url.path) {
                let bytes = try readBatteryFile(url)
                guard bytes.count == ClassicBattery.gbaClockSize, bytes.withUnsafeBytes({
                    rb_load_gba_rtc(session, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
                }) else { throw IPadStudioError("无法读取 GBA 实时时钟资料。") }
                loaded["GBA Clock"] = bytes
            }
        }
        return loaded
    }

    private var memoryFiles: [(UInt32, String)] { [(0, "Game.sav"), (1, "Game.rtc")] }

    private func readBatteryFile(_ url: URL) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= Self.maxStateSize else { throw IPadStudioError("游戏内存档大小异常。") }
        return try Data(contentsOf: url)
    }

    private func checkpointBattery() {
        guard let session, let folder = saveFolder else { return }
        lastWrite = .now
        do {
            for (id, name) in memoryFiles {
                let size = rb_memory_size(session, id)
                guard size > 0, size <= Self.maxStateSize else { continue }
                var bytes = Data(count: size)
                if bytes.withUnsafeMutableBytes({ rb_read_memory(session, id, $0.baseAddress, size) }) {
                    if id == 0, game?.platform == .gba, let stored = cachedMemory[name], stored.count < size,
                       let native = ClassicBattery.normalize(bytes, isGameBoyAdvance: true, expectedSize: stored.count) {
                        bytes = native
                    }
                    try writeBattery(bytes, as: name, in: folder)
                }
            }
            if game?.platform == .gba {
                var bytes = Data(count: ClassicBattery.gbaClockSize)
                if bytes.withUnsafeMutableBytes({ rb_save_gba_rtc(session, $0.baseAddress, $0.count) }) {
                    try writeBattery(bytes, as: "GBA Clock", in: folder)
                }
            }
        } catch {
            saveError = "保存游戏进度失败。\(error.localizedDescription)"
        }
    }

    private func writeBattery(_ bytes: Data, as name: String, in folder: URL) throws {
        guard cachedMemory[name] != bytes else { return }
        try bytes.write(to: folder.appending(path: name), options: .atomic)
        cachedMemory[name] = bytes
    }
}

import AppKit
import Combine
import CryptoKit
import Foundation
import GameController
import ModernPlatforms
import RetroBridge
import ROMCatalog

struct VideoFrame {
    let full: CGImage
    let top: CGImage?
    let touch: CGImage?
}

struct GameBoyPrint: Identifiable {
    let id: UUID
    let image: CGImage
}

@MainActor
final class VideoFeed: ObservableObject {
    @Published fileprivate(set) var frame: VideoFrame?
}

struct Snapshot: Codable {
    let coreID: String
    let romID: String
    let date: Date
    let bytes: Data
    let preview: Data?
    var allowsThreeDSBackupSwitch: Bool? = nil
}

private struct SnapshotPreview: Decodable {
    let coreID: String
    let romID: String
    let date: Date
    let preview: Data?
    let allowsThreeDSBackupSwitch: Bool?
}

struct SnapshotSlot: Identifiable {
    let id: Int
    let date: Date
    let preview: NSImage?
}

struct CableLinkRequest {
    let opponent: Game
    let firstSave: URL?
    let secondSave: URL?
    var infraredOnly = false
    var wirelessAdapter = false
    var eReader = false
}

enum RecordingState {
    case idle, recording, finishing
}

enum RecordingFormat {
    case mp4, gif
}

enum InputReplayMode {
    case idle, recording, playing, finished

    var isPlayback: Bool { self == .playing || self == .finished }
}

@MainActor
final class Runtime: ObservableObject {
    @Published private(set) var game: Game?
    @Published private(set) var linkedGame: Game?
    @Published private(set) var linkedByInfrared = false
    @Published private(set) var linkedByGBAWireless = false
    @Published private(set) var linkedEReader = false
    @Published private(set) var paused = false
    @Published private(set) var speed = 1
    @Published private(set) var gameBoyModel = GameBoyModel.automatic
    @Published private(set) var rewinding = false
    @Published private(set) var slots: [SnapshotSlot] = []
    @Published private(set) var alternateThreeDSSlots: [SnapshotSlot] = []
    @Published private(set) var historyAvailable = false
    @Published private(set) var framesPerSecond = 0
    @Published private(set) var supportsSnapshots = false
    @Published private(set) var dsResolution = DSResolution.native
    @Published private(set) var dsNetworkDNS: DSNetworkDNS?
    @Published private(set) var threeDSResolution = AzaharVulkanResolution.native
    @Published private(set) var threeDSTexturePackActive = false
    @Published private(set) var recordingState: RecordingState = .idle
    @Published private(set) var recordingFormat: RecordingFormat = .mp4
    @Published private(set) var recordingError: String?
    @Published private(set) var inputReplayMode: InputReplayMode = .idle
    @Published private(set) var inputReplayFrame = 0
    @Published private(set) var inputReplayFrameCount = 0
    @Published private(set) var cheats: [GameCheat] = []
    @Published private(set) var microphoneClipName: String?
    @Published private(set) var microphoneActive = false
    @Published private(set) var dsLiveMicrophoneStarting = false
    @Published private(set) var dsLiveMicrophoneActive = false
    @Published private(set) var gameBoyPrinterConnected = false
    @Published private(set) var gameBoyPrints: [GameBoyPrint] = []
    @Published private(set) var threeDSCameraImage: ThreeDSCameraImage?
    @Published private(set) var threeDSLiveCameraStarting = false
    @Published private(set) var threeDSLiveCameraActive = false
    @Published private(set) var threeDSLiveCameraError: String?
    @Published private(set) var threeDSStereo = ThreeDSStereoSettings()
    @Published private(set) var threeDSAim = CGPoint.zero
    @Published private(set) var threeDSInverted = false
    @Published private(set) var pocketWalkerAttached = false
    @Published private(set) var volume: Double
    @Published var muted = false {
        didSet {
            applyAudioVolume()
            if muted { audio.clear() }
        }
    }
    @Published var status: String?
    let video = VideoFeed()
    let threeDSCameraPreview = ThreeDSCameraPreview()
    let paths: StudioPaths

    private static let volumePreference = "gameAudioVolume"
    private static let maxLinkSaveBytes = ClassicBattery.gbaClockedSize
    private static let printerWidth = 160
    private static let printerPageRows = 4096
    private static let printerPageLimit = 24
    // Earlier mGBA 0756cfb builds share the timed core's state format.
    private static let legacyMGBAStateIDs: Set<String> = [
        "SHA256 digest: 66cceab1b4b0f818e2a9076afb8a60143ba6cfa3a279e8369f03f225c281d254",
        "SHA256 digest: 3a10bcdf7888252f898f53105ee6cb90e171f26c96ff7216d681d29d980108a8",
        "SHA256 digest: 6782a9d38524db88ba38bc1def2365ca0cac9f1ee002594e71720257e61fabca",
        "SHA256 digest: c86f1954c3b42d7f02a526c236608e62a4aeec218f73d7f9a8fa8c8ba8d82959",
        "SHA256 digest: f595eb588e80496ceb99991937376fd797803a8c4924ace9bb6d8fd7807b4da4",
        "SHA256 digest: 3326ba07ce5cb07f6219ab91ce0af737ed9913d1abbbd1abb53d99179f120d7e",
        "SHA256 digest: fd1530e2cb235ecdebe071b02c1b3e807e613291a6bf906571ea2fe9e280b455",
        "SHA256 digest: e966be6a98f148a8c7945e1390839ac3dd2b49e932908d70951bfa98f34caaac",
        "SHA256 digest: 1b1bf7680886474c07693f33cda0c1d0c2e8e949ac177a36c0bc9e15fe3e922d"
    ]
    // Earlier 2127.1.1 state-worker builds share the 3DS state format.
    private static let legacyAzaharStateIDs: Set<String> = [
        "SHA256 digest: 40530e001c8ec5b516460dbc6ac47f3df1bc48b85cbc2dd2e4f011956038514c",
        "SHA256 digest: 0c1bc5d53bbc14aba52f11a169226805a9733ad6060fb08089bc42517dd02112",
        "SHA256 digest: c309949292f9fdc108ea3770f73742dd5eb0f6b346402268f7f68c4fb5a89fa2",
        "SHA256 digest: 30418767d778f2b7e2e82060cc0432952050a698b2beeea09d295bd24a44a017",
        "SHA256 digest: c37cf38e5fdd0cabea8f0311352ce1a1f5b4fbf3df4f584ba5dacc785d23d7a0",
        "SHA256 digest: f7524c8e4546d8f380c4e43c43c732d90541c4965c49575901476743e28e1cdd"
    ]
    // These software and Vulkan builds restored the same Azahar guest state in both directions.
    private static let compatibleAzaharRendererStateIDs: Set<String> = [
        "SHA256 digest: ec515146b46599c6b808683db58d39dd5802979040fad0352a02df0384101197",
        "SHA256 digest: 25704a09d008d5cb062938bd8f657158df0e004977ecad87e282cbcb80e188a1",
        "SHA256 digest: adffbf977d0bfca4e7531c50299e7fd00df5d70dd2794ae511772961ee5d0ba4",
        "SHA256 digest: 6187b5744a072809ff1a0fc496ff077066005f53ecaccff038218d7ea351a340",
        "SHA256 digest: 5c205df623365d32f6ff2c357e44332279ed39a51c6ab4fddfea8c2c28ba47e7",
        "SHA256 digest: 109178cac7f3cdf2204b6493d4472490409b0ee4f0abaae8b14f844a40713b67",
        "SHA256 digest: 5ac0ae8efd5f4c13c617ff16a95aa9b5c98179ce91e9544dab3ce09d8f9ee385",
        "SHA256 digest: e757ec6c9a97f0608a2aeae0d11a3366a84983e9bab93f6d4ac94db90b01e6a7",
        "SHA256 digest: 0ea0b53769d467620b3bdfa50cbc94f7526d34e07e85d4956b83ec095642d672",
        "SHA256 digest: 6c5662beacb4baae73344d96641856958df030aff232c09beebb43349b2d17e2",
        "SHA256 digest: 4957ba31eeb12615ae6bf12098adda5dbce842e65946a36b4a3d3a113f283c0d",
        "SHA256 digest: 61fed55b7af1ce562ca799fa9986928fb44c94592e5d349e0b29fba72c6738f7",
        "SHA256 digest: f6025a9fbf53fa7ba0572f85ba6a091a5eed18557ae56e0c2b0348795e9014f6",
        "SHA256 digest: 4b92a482d06e2d79b6059cc9774362c608725d7ac6f36ff91d5cba33dacadf19",
        "SHA256 digest: d653662fc0070d34681b4fc60b65d6fe58ad35e9d11d4b20bb348be46893cc33",
        "SHA256 digest: 28d926418dd0545721ef2a7d64d785cba527cdf166f918d5bd35113c73bdd149",
        "SHA256 digest: 75d98b96aa778444e4f8efda712a0baaae06f37f4c38a8d478316e4c544d2f78",
        "SHA256 digest: 8451d9c5c7db6ec064ab601865dff0bdc0e3ace60c6bbf35c80019e257648c45",
        "SHA256 digest: 97194e7718a4424eb5eaab15dd290930c844733309c0bf779f9a81b15af19319",
        "SHA256 digest: 89087fb7eae2329b08561aea884a91a0d2eef7a12ea4008fda0950d54b443864",
        "SHA256 digest: 5ee218f19dcb738ee031df2f5705164624e9c9eb78fd76d3937118ed47c2e1df",
        "SHA256 digest: 75d114163ecb257dc7e6c61e92e3b1e20175611ff29aeadae0bf88e5c9262c53",
        "SHA256 digest: 760697ac1cd7eb89b64b2073b5e40188637b3c147f170d8eceedf698e87687f8",
        "SHA256 digest: cf4fd5b92655f971d388ce8f2d550538e0f7c4954c820034733443a0f7bb4aa1",
        "SHA256 digest: b118bb1ed593849b84a54b8c2f6a3315b5dc75f681b52f46102b002bcf707aa0",
        "SHA256 digest: 6c8e098023aa30268a932ab23a9144d31f677c5e1745b183085297a9787d7843"
    ]
    private static let streamingAzaharStateVersions: Set<String> = [
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1",
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+vk1+textures1+cheats1+motion1+state-stream1",
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1+motion1+state-stream1+host-clock1",
        "2127.1.1+state-workers1+save-roots1+camera1+stereo1+vk1+textures1+cheats1+motion1+state-stream1+host-clock1"
    ]
    private static let azaharROMRebindSuffix = "+rom-rebind1"
    // States can cross renderer builds. Replays also depend on the original renderer.
    private static let dsSoftwareReplayIDs: Set<String> = [
        "SHA256 digest: 81ac8a8d0dd97dcea99839c0587b18a2cf42a593e4cb1a59f2b0b7ae7af71852",
        "SHA256 digest: 8926ac7ddda58c61d87b6c420b8006d7600ddecbaab55839079d035e22a3807a",
        "SHA256 digest: 4c9008cc1cd9b91f85de91258253079aec90a9f688a16c8216dd9cc6cfb5c894",
        "SHA256 digest: 6e8b63c815ade185f018a728d736051fd3f773bac3e0d1f8dc6268bc2259c65e",
        "SHA256 digest: a1d93f1b99362db071f5204deab045e5777d892a1a113a9b5900e7a3040f8897",
        "SHA256 digest: 20d14deb90bdf45bb1aa5e18fa66be1c487b07f56842bd5201e21b42d90e040d",
        "SHA256 digest: 7111baae76ea5e0e31cc0aef6f41a2d9795030a284b5cf364650301f8a0745db",
        "SHA256 digest: d45370254f0c42b5c7a9044aa2af0303b141bc04028370b074c99359ca97952a"
    ]
    private static let dsOpenGLReplayIDs: Set<String> = [
        "SHA256 digest: fb9fe8fa2f8847b9bd0d8820de8e09bb953b6b434764cc906e473a6425689138",
        "SHA256 digest: 97506a8de991ab8d5046c1166987ba0ae0f252bc3d52f55ccd860182c3726d3e",
        "SHA256 digest: 6a2d2e5cbb436f1ce1a6a3495c045e80ace3765454e15ede99b8e876ccfe41ca",
        "SHA256 digest: 0ba95ce979c9bd9701d0e8fe933221a66432c71e127541978b75dfc14b273663",
        "SHA256 digest: a0f394ca176caf4531d56acd0ff5092615c9f4ae4ed17bf4dbe3ce7890fe9de4",
        "SHA256 digest: d4efd8b4b67cc627fb3e6bcb2c07a9ed7a1b4af28b717d32c05ed34b1ab629e6",
        "SHA256 digest: ceeed64e6ea49f7b52450878b7611f076acc062c4251db064e7d32b1d51fe288",
        "SHA256 digest: eb90145bf9d78f673f7b373ad2bd6e85bc727662bca0472fe830e107a807e652"
    ]
    private static let compatibleDSStateIDs = dsSoftwareReplayIDs.union(dsOpenGLReplayIDs)
    var supportsRewind: Bool { supportsSnapshots && game?.platform != .threeDS && inputReplayMode == .idle }
    var supportsCheats: Bool { cheatFile != nil && session.map { rb_cheats_supported($0) } == true }
    var supportsMicrophone: Bool { session.map { rb_microphone_rate($0) != 0 } ?? false }
    var supportsThreeDSCamera: Bool { session.map { rb_3ds_camera_supported($0) } ?? false }
    var supportsThreeDSStereo: Bool { session.map { rb_3ds_stereo_supported($0) } ?? false }
    var supportsThreeDSMotion: Bool { session.map { rb_3ds_motion_supported($0) } ?? false }
    var supportsGameBoyPrinter: Bool { session.map { rb_game_boy_printer_supported($0) } ?? false }
    private(set) var supportsMBC3BatteryExchange = false
    var supportsInputReplay: Bool {
        supportsSnapshots && linkedGame == nil && game?.slot2 == nil &&
            [.gb, .gbc, .gba, .ds].contains(game?.platform)
    }
    var currentSaveDirectory: URL? { memoryTargets.first?.url.deletingLastPathComponent() }
    var eReaderPlayers: [Int] { (0..<(linkedGame == nil ? 1 : 2)).filter { pendingEReaderCards(player: $0) >= 0 } }
    private(set) var dsLinkRole: Int?
    var dsLinkBatterySize: Int { session.map { rb_memory_size($0, 0) } ?? 0 }
    var canPause: Bool { dsLinkRole == nil && !pocketWalkerAttached }
    var canChangeSpeed: Bool { linkedGame == nil && canPause }

    private var session: OpaquePointer?
    private var liveCamera: (id: UUID, source: any ThreeDSLiveCamera)?
    private var liveMicrophone: (id: UUID, source: any DSLiveMicrophone)?
    private var lastLiveCameraFrame = 0.0
    private var saveProfileAccess: [SaveProfileAccess] = []
    private var timer: Timer?
    private var printerPaper = Data()
    private var printerContinuation = false
    private let audio = AudioOutput()
    private let preferences: UserDefaults
    private enum ActiveRecording {
        case mp4(GameplayRecorder)
        case gif(GameplayGIFRecorder)

        func finish(_ completion: @escaping (Result<URL, Error>) -> Void) {
            switch self {
            case .mp4(let recorder): recorder.finish(completion)
            case .gif(let recorder): recorder.finish(completion)
            }
        }
    }

    private var recorder: ActiveRecording?
    private var recordingCompletions: [() -> Void] = []
    private var cheatFile: URL?
    private var frameNumber = 0
    private var timingFrame = 0
    private var timingStart = Date()
    private var videoSequence: UInt64?
    private var lastSave = Date.distantPast
    private var lastWritten: [UInt32: Data] = [:]
    private var memoryTargets: [(id: UInt32, url: URL)] = []
    private var coreID = ""
    private var readableStateCoreIDs: Set<String> = []
    private var alternateThreeDSROMIDs: Set<String> = []
    private var usesThreeDSProgramOverrides = false
    private var romID = ""
    private var inputReplaySystemID = ""
    private var snapshotUpdateID: String?
    private var snapshotDSNetworkID: String?

    private final class InputRecording {
        let url: URL
        let previousSpeed: Int
        var replay: InputReplay

        init(at url: URL, replay: InputReplay, previousSpeed: Int) {
            self.url = url
            self.replay = replay
            self.previousSpeed = previousSpeed
        }
    }

    private struct InputReplayCheckpoint {
        let state: Data
        let memory: [UInt32: Data]
        let picture: VideoFrame?
        let paused: Bool
        let speed: Int
    }

    private struct InputPlayback {
        var cursor: InputReplay.Cursor
        let expectedDigest: Data?
        let checkpoint: InputReplayCheckpoint
    }

    private struct DSPaths {
        let core: URL
        let system: URL
        let saves: URL
        let resolution: DSResolution
        let customDNS: DSNetworkDNS?
    }

    private var inputRecording: InputRecording?
    private var inputPlayback: InputPlayback?
    private var dsPaths: DSPaths?
    private var dsPlaybackFolder: URL?
    private struct RewindPoint {
        let data: Data
        let compressed: Bool
    }

    private var history = [RewindPoint]()
    private var historySize = 0
    private var pointerX: Int16 = 0
    private var pointerY: Int16 = 0
    private var pointerDown = false
    private var keys = Set<UInt16>()
    private var keyMonitor: Any?
    private var inputSuspended = false
    private var holdFast = false
    private var holdRewind = false
    private var rewindTick = 0
    private var microphoneHeld = false
    private var microphoneFramesRemaining = 0
    private var microphoneClipDuration: Double?
    private var microphoneClipSamples: [Int16] = []

    private let keysToButtons: [UInt16: Int] = [
        6: 0, 1: 1, 60: 2, 36: 3,
        126: 4, 125: 5, 123: 6, 124: 7,
        7: 8, 0: 9, 12: 10, 13: 11,
    ]
    private let secondPlayerKeys: [UInt16: Int] = [
        3: 0, 19: 2, 18: 3, 34: 4, 40: 5, 38: 6, 37: 7, 5: 8, 15: 10, 17: 11,
    ]

    init(paths: StudioPaths, preferences: UserDefaults = .standard) {
        self.paths = paths
        self.preferences = preferences
        let savedVolume = preferences.object(forKey: Self.volumePreference) as? Double ?? 1
        volume = savedVolume.isFinite ? min(max(savedVolume, 0), 1) : 1
        applyAudioVolume()
    }

    func setVolume(_ value: Double) {
        guard value.isFinite else { return }
        let level = min(max(value, 0), 1)
        guard level != volume else { return }
        volume = level
        applyAudioVolume()
        preferences.set(level, forKey: Self.volumePreference)
    }

    private func applyAudioVolume() {
        audio.volume = muted ? 0 : Float(volume)
    }

    func open(_ game: Game, link: CableLinkRequest? = nil, printer: Bool = false,
              dsLink: DSLinkPlayer? = nil, pocketWalker: PocketWalkerConnection? = nil) throws {
        try open(game, link: link, printer: printer, dsLink: dsLink, pocketWalker: pocketWalker, retainedGBSaveLock: nil)
    }

    private func open(_ game: Game, link: CableLinkRequest? = nil, printer: Bool = false,
                      dsLink: DSLinkPlayer? = nil, pocketWalker: PocketWalkerConnection? = nil,
                      retainedGBSaveLock: SaveProfileAccess?) throws {
        let program: URL
        if game.platform == .threeDS {
            if ModernLauncher.azaharUpdateInProgress { throw ModernLaunchError.azaharUpdateInProgress }
            if let installed = game.threeDSInstalledApplication {
                program = try installed.program(in: paths.azaharBuiltInSDCard(for: game))
            } else {
                try ModernLauncher.checkThreeDSLaunch(game.url)
                program = game.url
            }
        } else {
            program = game.url
        }
        if printer, link != nil || (game.platform != .gb && game.platform != .gbc) {
            throw StudioError("请选择一款 Game Boy 或 Game Boy Color 游戏连接打印机。")
        }
        let model = link == nil && !printer ? game.gameBoyModel : .automatic
        if model != .automatic, !GameBoyModel.available(for: game).contains(model) {
            throw StudioError("这张卡带不支持所选的 Game Boy 主机模式。请在游戏库选择自动模式。")
        }
        let cable: LinkCable?
        if let link {
            guard let supported = game.platform.cable, supported == link.opponent.platform.cable else {
                throw StudioError("请选择支持同一种联机线的两款游戏。")
            }
            if link.infraredOnly, game.platform != .gbc || link.opponent.platform != .gbc {
                throw StudioError("请选择两款 Game Boy Color 游戏使用红外联机。")
            }
            if link.wirelessAdapter, supported != .gameBoyAdvance {
                throw StudioError("请选择两款 Game Boy Advance 游戏使用无线适配器。")
            }
            if link.eReader {
                guard supported == .gameBoyAdvance, EReaderCartridge.canLink(link.opponent),
                      !link.wirelessAdapter, game.id != link.opponent.id else {
                    throw StudioError("请选择一台支持联机线的 e-Reader 作为玩家 2。")
                }
                guard EReaderCartridge.canLink(link.opponent, to: game) else {
                    throw StudioError("这款日版宝可梦需要日版 Card e-Reader+ 联机。")
                }
            }
            cable = supported
        } else {
            cable = nil
        }
        let linkSeeds = try readLinkSeeds(link)
        let resolution = game.platform == .ds && dsLink == nil && pocketWalker == nil ? game.dsResolution : .native
        let readerCore = cable == nil && EReaderCartridge.isReader(game) ? try? paths.core(EReaderCartridge.coreName) : nil
        let singleCore: String?
        if dsLink != nil || pocketWalker != nil {
            singleCore = DSInfraredSession.coreName
        } else if printer {
            singleCore = LinkCable.gameBoy.coreName
        } else if resolution != .native {
            singleCore = DSResolution.coreName
        } else {
            singleCore = game.slot2?.hasSave == true ? Slot2Cartridge.saveCore : game.platform.core
        }
        guard let coreName = cable?.coreName ?? singleCore else {
            throw StudioError("该平台需要外部模拟器。")
        }
        let enhanced = coreName == game.platform.core
            ? game.platform.romPlatform.optionalCoreName.flatMap { try? paths.core($0) } : nil
        let primarySave = paths.gameDirectory(game)
        let usesProgramOverrides = game.platform == .threeDS && ThreeDSFile.hasProgramOverrides(at: program)
        let readerSave = link.flatMap { request in
            request.eReader && EReaderCartridge.sharesGameSave(game) ? paths.gameDirectory(request.opponent) : nil
        }
        let directory: URL
        if let dsLink {
            directory = dsLink.saves
        } else if let link, let cable {
            directory = paths.linkDirectory(cable, game, with: link.opponent)
        } else {
            directory = paths.gameDirectory(game)
        }
        let soloDS = game.platform == .ds && dsLink == nil
        let managedSlot2 = soloDS && game.slot2?.pair != nil ? game.slot2 : nil
        let adoptedDS = soloDS && managedSlot2 == nil && game.dsSaveProfile != nil
        let transferSession = dsLink?.usesDownloadPlay == true
        let preparedDSLink = dsLink?.requiresPreparedSaves == true
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.system, withIntermediateDirectories: true)
        let digest = link == nil ? try fingerprint(program) : nil
        if let installed = game.threeDSInstalledApplication,
           digest?.map({ String(format: "%02x", $0) }).joined() != installed.programHash {
            throw StudioError("已安装的 3DS 程序校验失败。原有游戏进度已保留。")
        }
        var updateID: String?
        var updateIdentified = true
        if game.platform == .threeDS, let titleID = game.threeDSBaseTitleID {
            do {
                let store = ThreeDSUpdateStore(sdCard: paths.azaharBuiltInSDCard(for: game), baseTitleID: titleID)
                if let active = try store.activeVersion() {
                    updateID = active.fingerprint
                    updateIdentified = updateID != nil
                }
            } catch { updateIdentified = false }
        }
        let cartridgeDigest = try game.slot2.map {
            try fingerprint($0.rom).description
        }
        if let cartridge = game.slot2, link == nil {
            try FileManager.default.createDirectory(at: paths.slot2Directory(game, cartridge: cartridge), withIntermediateDirectories: true)
        }
        try close()
        let dsSystem = paths.dsSystemProfile
        let customDNS = soloDS && pocketWalker == nil ? dsSystem.customDNS : nil
        let systemDirectory: URL
        if let dsLink {
            systemDirectory = dsLink.system
        } else if let customDNS {
            systemDirectory = try dsSystem.networkWorkingDirectory(for: customDNS, language: game.dsFirmwareLanguage)
        } else if game.platform == .ds {
            systemDirectory = try dsSystem.workingDirectory(language: game.dsFirmwareLanguage)
        } else {
            systemDirectory = paths.system
        }
        var access: [SaveProfileAccess] = []
        if link != nil { access.append(try SaveProfileAccess(directory)) }
        var clockSeedAccess: [SaveProfileAccess] = []
        defer { withExtendedLifetime(clockSeedAccess) {} }
        if let link, readerSave == nil {
            let players: [(id: UInt32, game: Game, file: String)] = [
                (0, game, "Player 1.sav"), (3, link.opponent, "Player 2.sav"),
            ]
            let roots = Set(players.compactMap { player -> URL? in
                guard linkSeeds[player.id] == nil else { return nil }
                let target = directory.appending(path: player.file)
                let exists = FileManager.default.fileExists(atPath: target.path)
                if cable == .gameBoy {
                    guard !exists, ClassicRTC.containsMBC3Timer(player.game.url) else { return nil }
                } else if exists {
                    let size = (try? target.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
                    guard size == ClassicBattery.gbaLinkSize else { return nil }
                }
                return paths.gameDirectory(player.game)
            })
            for root in roots.sorted(by: { $0.path < $1.path }) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                clockSeedAccess.append(try SaveProfileAccess(root))
            }
            if cable == .gameBoy {
                for root in roots {
                    if let player = players.first(where: { paths.gameDirectory($0.game) == root }) {
                        try GameBoyBatteryImport.recover(for: player.game, paths: paths)
                    }
                }
            }
        }
        if let readerSave {
            access += try [primarySave, readerSave].sorted { $0.path < $1.path }.map { folder in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return try SaveProfileAccess(folder)
            }
        } else if (game.platform.cable != nil && link == nil) || soloDS || game.platform == .threeDS {
            access.append(try retainedGBSaveLock ?? SaveProfileAccess(primarySave))
        }
        if game.platform.cable == .gameBoy, link == nil {
            try GameBoyBatteryImport.recover(for: game, paths: paths)
        }
        if customDNS != nil || (soloDS && game.dsFirmwareLanguage != .firmware) {
            do { access.append(try SaveProfileAccess(systemDirectory)) }
            catch { throw StudioError("无法访问 DS 系统工作资料，或另一会话仍在使用这套资料。") }
        }
        let texturePack = game.threeDSTexturePackEnabled ? ThreeDSTexturePack(for: game, paths: paths) : nil
        let hasTexturePack = texturePack?.installedDirectory != nil
        let useTextures = hasTexturePack && texturePack?.isUsable() == true
        let requestedThreeDSResolution = game.threeDSResolution
        let vulkan = game.platform == .threeDS && (requestedThreeDSResolution != .native || useTextures)
            ? paths.threeDSVulkanRenderer() : nil
        let core = try vulkan?.core ?? readerCore ?? enhanced ?? paths.core(coreName)
        let coreDigest = link == nil && dsLink == nil ? try fingerprint(core).description : ""
        let dsLaunch = game.platform == .ds
            ? DSPaths(core: core, system: systemDirectory, saves: directory, resolution: resolution, customDNS: customDNS)
            : nil
        let targets: [(id: UInt32, url: URL)]
        if readerSave != nil, let link {
            targets = [(0, paths.classicBatteryURL(game)), (3, paths.classicBatteryURL(link.opponent))]
        } else if link != nil {
            targets = [(0, directory.appendingPathComponent("Player 1.sav")),
                       (1, directory.appendingPathComponent("Player 1.rtc")),
                       (3, directory.appendingPathComponent("Player 2.sav")),
                       (4, directory.appendingPathComponent("Player 2.rtc"))]
        } else {
            let battery: URL
            if let managedSlot2 {
                battery = paths.slot2DSSave(game, cartridge: managedSlot2)
            } else if soloDS {
                battery = paths.dsBatteryURL(game)
            } else if game.platform.cable != nil {
                battery = paths.classicBatteryURL(game)
            } else {
                battery = directory.appending(path: "Game.sav")
            }
            let clock = game.platform.cable == .gameBoy
                ? paths.classicClockURL(game, printer: printer)
                : directory.appending(path: "Clock.rtc")
            targets = [(0, battery), (1, clock)]
        }
        var error = [CChar](repeating: 0, count: 1024)
        let candidate: OpaquePointer?
        if let link, let cable {
            switch cable {
            case .gameBoy:
                if link.infraredOnly {
                    candidate = rb_create_with_gbc_infrared(core.path, game.url.path, link.opponent.url.path,
                                                            systemDirectory.path, directory.path, &error, error.count)
                } else {
                    candidate = rb_create_with_gb_link(core.path, game.url.path, link.opponent.url.path,
                                                       systemDirectory.path, directory.path, &error, error.count)
                }
            case .gameBoyAdvance:
                if link.wirelessAdapter {
                    candidate = rb_create_with_gba_wireless(core.path, game.url.path, link.opponent.url.path,
                                                            systemDirectory.path, directory.path, &error, error.count)
                } else {
                    candidate = rb_create_with_gba_link(core.path, game.url.path, link.opponent.url.path,
                                                        systemDirectory.path, directory.path, &error, error.count)
                }
            }
        } else if let dsLink, dsLink.usesDownloadPlay {
            candidate = rb_create_ds_transfer_with_language(
                core.path, game.url.path, systemDirectory.path, directory.path,
                dsLink.role == 2, game.preferredDSInterpreter == true, game.dsFirmwareLanguage.coreOption,
                &error, error.count)
        } else if let dsLaunch {
            let slot = game.slot2
            if soloDS, let slot, slot.hasSave {
                try Slot2PairedSaves.prepareCartridgeSave(paths: paths, host: game, cartridge: slot)
            }
            let save = slot.flatMap { $0.hasSave ? paths.slot2Save(game, cartridge: $0) : nil }
            let openDS = {
                self.makeDSSession(game, paths: dsLaunch, gba: slot?.rom, gbaSave: save, error: &error)
            }
            if let pocketWalker { candidate = try pocketWalker.withCartridge(openDS) }
            else { candidate = openDS() }
        } else if let vulkan {
            candidate = rb_create_3ds_with_textures(core.path, program.path, systemDirectory.path, directory.path,
                                                   vulkan.driver.path, UInt32(requestedThreeDSResolution.rawValue),
                                                   useTextures, false, &error, error.count)
        } else if let coreModel = model.coreOption {
            candidate = rb_create_game_boy(core.path, game.url.path, systemDirectory.path, directory.path,
                                           coreModel, model == .superGameBoy, &error, error.count)
        } else {
            candidate = rb_create(core.path, program.path, systemDirectory.path, directory.path, &error, error.count)
        }
        guard let newSession = candidate else {
            let message = String(cString: error)
            if game.platform == .ds, let issue = DSBootIssue(coreDiagnostic: message) { throw issue }
            throw StudioError(message)
        }
        if game.platform == .ds { _ = rb_set_ds_host_clock(newSession, game.dsClock == .mac) }
        var validatedSaves: [UInt32: Data] = [:]
        do {
            if printer, !rb_set_game_boy_printer(newSession, true) {
                throw StudioError("当前 SameBoy 内核不支持 Game Boy 打印机。")
            }
            if let pocketWalker, !pocketWalker.cartridgeReady || !pocketWalker.accessoryReady {
                throw StudioError("无法建立卡带与 Pokéwalker 的红外连接。")
            }
            if link?.eReader == true, rb_ereader_pending(newSession, 1) < 0 {
                throw StudioError("当前联机内核无法启动这台 e-Reader。")
            }
            if readerSave != nil, let link {
                for (id, url) in targets {
                    let player = id == 0 ? game : link.opponent
                    guard player.classicSaveProfile != nil || FileManager.default.fileExists(atPath: url.path) else { continue }
                    guard let battery = storedClassicBattery(url, platform: player.platform,
                                                             size: rb_memory_size(newSession, id)),
                          copyMemory(battery.payload, id: id, into: newSession) else {
                        throw StudioError("玩家 \(id == 0 ? 1 : 2) 的普通存档与联机内核不匹配。")
                    }
                    validatedSaves[id] = battery.stored
                }
            }
            if link == nil, game.platform.cable != nil, game.classicSaveProfile != nil, let battery = targets.first?.url {
                guard let save = storedClassicBattery(battery, platform: game.platform, size: rb_memory_size(newSession, 0)),
                      copyMemory(save.payload, id: 0, into: newSession) else {
                    throw StudioError("「\(game.title)」选用的联机存档缺失或大小不匹配。")
                }
                validatedSaves[0] = save.stored
            }
            if (transferSession || preparedDSLink || adoptedDS || managedSlot2 != nil), let battery = targets.first?.url,
               adoptedDS || managedSlot2?.pair?.dsHadSave == true || FileManager.default.fileExists(atPath: battery.path) {
                let info = try? battery.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                let size = rb_memory_size(newSession, 0)
                guard info?.isRegularFile == true, size > 0, info?.fileSize == size,
                      let bytes = try? Data(contentsOf: battery), copyMemory(bytes, id: 0, into: newSession) else {
                    throw StudioError("「\(game.title)」的游戏内存档缺失或大小不匹配。")
                }
                validatedSaves[0] = bytes
            }
            // Validate both players' imports before creating backups or replacing any live save.
            for (id, url) in targets {
                guard let bytes = linkSeeds[id] else { continue }
                let size = rb_memory_size(newSession, id)
                let platform = id == 0 ? game.platform : link?.opponent.platform ?? game.platform
                guard let normalized = ClassicBattery.normalize(bytes, platform: platform, expectedSize: size) else {
                    let player = id == 0 ? 1 : 2
                    let explanation = size > 0 ? "请选择 \(size) 字节的游戏内存档。" : "这款游戏没有可导入的卡带存档。"
                    throw StudioError("玩家 \(player) 的存档不匹配。\(explanation)")
                }
                guard copyMemory(normalized, id: id, into: newSession) else {
                    throw StudioError("无法载入 \(url.lastPathComponent)。")
                }
            }
            for (id, url) in targets where linkSeeds[id] != nil && FileManager.default.fileExists(atPath: url.path) {
                let backup = url.deletingPathExtension().appendingPathExtension("before-import.sav")
                try Data(contentsOf: url).write(to: backup, options: .atomic)
            }
        } catch {
            rb_destroy(newSession)
            throw error
        }
        session = newSession
        saveProfileAccess = access
        coreID = coreDigest
        readableStateCoreIDs = [coreDigest]
        if game.platform == .ds, Self.compatibleDSStateIDs.contains(coreDigest) {
            readableStateCoreIDs.formUnion(Self.compatibleDSStateIDs)
        }
        let libraryVersion = rb_library_version(newSession).map { String(cString: $0) }
        let rebindVersion = libraryVersion.flatMap { version -> String? in
            guard version.hasSuffix(Self.azaharROMRebindSuffix) else { return nil }
            return String(version.dropLast(Self.azaharROMRebindSuffix.count))
        }
        let supportsThreeDSRebinding = game.platform == .threeDS &&
            rebindVersion.map(Self.streamingAzaharStateVersions.contains) == true
        usesThreeDSProgramOverrides = usesProgramOverrides
        if game.platform == .threeDS,
           Self.compatibleAzaharRendererStateIDs.contains(coreDigest) ||
            libraryVersion.map(Self.streamingAzaharStateVersions.contains) == true || supportsThreeDSRebinding {
            readableStateCoreIDs.formUnion(Self.compatibleAzaharRendererStateIDs)
        }
        if enhanced != nil, let version = libraryVersion {
            if version.contains("-0756cfb"), version.split(separator: "+").contains("cheat-reset1") {
                readableStateCoreIDs.formUnion(Self.legacyMGBAStateIDs)
            }
            var stateVersion = version
            for suffix in [Self.azaharROMRebindSuffix, "+host-clock1", "+state-stream1", "+motion1"]
                where stateVersion.hasSuffix(suffix) {
                stateVersion.removeLast(suffix.count)
            }
            if stateVersion == "2127.1.1+state-workers1+save-roots1" ||
                stateVersion == "2127.1.1+state-workers1+save-roots1+camera1" ||
                stateVersion == "2127.1.1+state-workers1+save-roots1+camera1+stereo1" ||
                stateVersion == "2127.1.1+state-workers1+save-roots1+camera1+stereo1+cheats1" {
                readableStateCoreIDs.formUnion(Self.legacyAzaharStateIDs)
            }
        }
        gameBoyModel = model
        dsNetworkDNS = customDNS
        snapshotDSNetworkID = customDNS.map { _ in systemDirectory.lastPathComponent }
        let dsLanguageID = game.platform == .ds ? game.dsFirmwareLanguage.coreOption.map { "DS language \($0)" } : nil
        romID = [digest?.description ?? "", cartridgeDigest, updateID, model.stateKey, snapshotDSNetworkID, dsLanguageID]
            .compactMap { $0 }.joined(separator: "/")
        if supportsThreeDSRebinding, !usesProgramOverrides, let digest, let identity = game.threeDSBackupIdentity {
            let isCompressed = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
            let peers = identity.alternateDigests(current: digest.description, isCompressed: isCompressed)
            alternateThreeDSROMIDs = Set(peers.map { digest in
                updateID.map { "\(digest)/\($0)" } ?? digest
            })
        }
        snapshotUpdateID = updateID
        linkedGame = link?.opponent
        linkedByInfrared = link?.infraredOnly == true
        linkedByGBAWireless = link?.wirelessAdapter == true
        linkedEReader = link?.eReader == true
        gameBoyPrinterConnected = printer
        dsLinkRole = dsLink?.role
        dsResolution = resolution
        threeDSResolution = vulkan == nil ? .native : requestedThreeDSResolution
        threeDSTexturePackActive = vulkan != nil && useTextures
        pocketWalkerAttached = pocketWalker != nil
        supportsMBC3BatteryExchange = game.platform.cable == .gameBoy && link == nil && !printer &&
            rb_memory_size(newSession, 1) == ClassicRTC.Format.mgba.byteCount && ClassicRTC.containsMBC3Timer(game.url)
        self.game = game
        supportsSnapshots = link == nil && canPause && !printer && updateIdentified && rb_snapshots_supported(newSession)
        if supportsInputReplay {
            inputReplaySystemID = replaySystemIdentity(game, directory: systemDirectory)
            dsPaths = dsLaunch
        }
        paused = false
        speed = 1
        if !updateIdentified {
            status = "无法识别已安装的 3DS 更新，即时存读档和作弊码已停用。"
        } else if hasTexturePack && !threeDSTexturePackActive {
            status = useTextures ? "此构建缺少 3DS Vulkan，材质包暂未启用。" : "材质包有损坏或配置无效，本次未启用。"
        } else {
            status = nil
        }
        frameNumber = 0
        timingFrame = 0
        timingStart = .now
        framesPerSecond = 0
        videoSequence = nil
        lastSave = .now
        lastWritten = validatedSaves
        memoryTargets = targets
        if game.platform == .gba {
            for (id, bytes) in validatedSaves.merging(linkSeeds, uniquingKeysWith: { _, seed in seed }) {
                updateGBABatteryClock(ClassicBattery.gbaClock(in: bytes), id: id, in: newSession)
            }
        }
        var seededBatteries: Set<UInt32> = []
        for (id, url) in targets where linkSeeds[id] == nil && readerSave == nil && validatedSaves[id] == nil {
            let size = rb_memory_size(newSession, id)
            guard size > 0 else { continue }
            let existing = try? Data(contentsOf: url)
            if existing == nil && FileManager.default.fileExists(atPath: url.path) {
                status = "无法读取存档：\(url.lastPathComponent)"
                incompatibleMemory.insert(id)
                continue
            }
            let player = id < 3 ? game : link?.opponent ?? game
            let isBattery = id == 0 || id == 3
            let seed: Data?
            if existing != nil {
                seed = nil
            } else if isBattery, (link != nil || dsLink != nil), !transferSession, !preparedDSLink {
                seed = soloSave(for: player, size: size)
            } else if !isBattery, cable == .gameBoy, seededBatteries.contains(id - 1),
                      ClassicRTC.containsMBC3Timer(player.url) {
                seed = classicClockSeed(for: player, printer: false, to: .sameBoy, useActiveClock: true)
            } else if link == nil, game.platform.cable == .gameBoy, game.classicSaveProfile != nil,
                      ClassicRTC.containsMBC3Timer(game.url) {
                seed = classicClockSeed(for: game, printer: printer, to: printer ? .sameBoy : .mgba,
                                        useActiveClock: false)
            } else {
                seed = nil
            }
            guard let bytes = existing ?? seed else { continue }
            let payload = isBattery
                ? ClassicBattery.normalize(bytes, platform: player.platform, expectedSize: size) : bytes
            if let payload, copyMemory(payload, id: id, into: newSession) {
                if isBattery, player.platform == .gba {
                    let clock = ClassicBattery.gbaClock(in: bytes)
                    if clock == nil, cable == .gameBoyAdvance, existing?.count == ClassicBattery.gbaLinkSize {
                        // Older link saves contain Flash only. Keep that progress and seed just the clock.
                        let soloClock = soloSave(for: player, size: size).flatMap(ClassicBattery.gbaClock(in:))
                        updateGBABatteryClock(soloClock, id: id, in: newSession, preserveUnrecognized: false)
                    } else {
                        updateGBABatteryClock(clock, id: id, in: newSession)
                    }
                }
                if existing != nil { lastWritten[id] = bytes }
                else if isBattery { seededBatteries.insert(id) }
            } else {
                status = "存档大小与此内核不匹配：\(url.lastPathComponent)"
                incompatibleMemory.insert(id)
            }
        }
        if let digest, updateIdentified, rb_cheats_supported(newSession) {
            let identity = digest.map { String(format: "%02x", $0) }.joined()
            let versionedIdentity = updateID.map { "\(identity)-\($0)" } ?? identity
            cheatFile = directory.appending(path: "Cheats", directoryHint: .isDirectory)
                .appending(path: "\(versionedIdentity).json")
            loadCheats(for: newSession)
        }
        refreshSlots()
        let rate = rb_audio(newSession).sampleRate
        if rate > 0 {
            do { try audio.start(sampleRate: rate) }
            catch { status = "声音暂不可用：\(error.localizedDescription)" }
        }
        installInputMonitor()
        tick()
        startTimer()
    }

    private func makeDSSession(_ game: Game, paths: DSPaths, gba: URL? = nil, gbaSave: URL? = nil,
                               error: inout [CChar]) -> OpaquePointer? {
        rb_create_ds_with_options(paths.core.path, game.url.path, gba?.path, gbaSave?.path,
                                  paths.system.path, paths.saves.path, game.preferredDSInterpreter == true,
                                  UInt32(paths.resolution.rawValue), paths.customDNS?.address,
                                  game.dsFirmwareLanguage.coreOption, &error, error.count)
    }

    private func fingerprint(_ url: URL) throws -> SHA256.Digest {
        SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func replaySystemIdentity(_ game: Game, directory: URL) -> String {
        let settings: [String] = switch game.platform {
        case .gb, .gbc: ["gb_bios.bin", "gbc_bios.bin", "sgb_bios.bin"]
        case .gba: ["gba_bios.bin"]
        case .ds: []
        default: []
        }
        let fingerprints = settings.map { name in
            (try? fingerprint(directory.appending(path: name)).description) ?? "missing"
        }
        // melonDS rewrites the working firmware or creates a Wi-Fi file on normal exit. The
        // profile directory identifies the original system images and survives those writes.
        let profile = game.platform == .ds ? directory.lastPathComponent : ""
        var parts = [game.preferredDSInterpreter == true ? "interpreter" : "default", profile] + fingerprints
        if game.platform == .ds, dsResolution != .native { parts.append("OpenGL-\(dsResolution.rawValue)") }
        return SHA256.hash(data: Data(parts.joined(separator: "/").utf8)).description
    }

    private func readLinkSeeds(_ request: CableLinkRequest?) throws -> [UInt32: Data] {
        guard let request else { return [:] }
        var seeds: [UInt32: Data] = [:]
        let files: [(UInt32, URL?)] = [(0, request.firstSave), (3, request.secondSave)]
        for (id, source) in files {
            guard let source else { continue }
            let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize,
                  (1...Self.maxLinkSaveBytes).contains(size) else {
                throw StudioError("请选择有效的卡带游戏内存档。")
            }
            let data = try Data(contentsOf: source)
            guard data.count == size else {
                throw StudioError("存档文件大小发生了变化，请重新选择。")
            }
            seeds[id] = data
        }
        return seeds
    }

    private func soloSave(for game: Game, size: Int) -> Data? {
        let url = game.platform == .ds ? paths.dsBatteryURL(game) : paths.classicBatteryURL(game)
        return storedClassicBattery(url, platform: game.platform, size: size)?.stored
    }

    private func classicClockSeed(for game: Game, printer: Bool, to format: ClassicRTC.Format,
                                  useActiveClock: Bool) -> Data? {
        let active = paths.classicClockURL(game, printer: printer)
        let legacy = paths.classicClockURL(game, printer: printer, legacy: true)
        let source = useActiveClock && FileManager.default.fileExists(atPath: active.path) ? active : legacy
        let sourceFormat: ClassicRTC.Format = printer ? .sameBoy : .mgba
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        guard let info = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, info.fileSize == sourceFormat.byteCount,
              let bytes = try? Data(contentsOf: source),
              let converted = ClassicRTC.convert(bytes, from: sourceFormat, to: format) else {
            status = "无法载入时钟：\(source.lastPathComponent)"
            return nil
        }
        return converted
    }

    private func storedClassicBattery(_ url: URL, platform: Platform, size: Int) -> (stored: Data, payload: Data)? {
        guard size > 0, let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let length = values.fileSize,
              length == size || (platform == .gba &&
                  (ClassicBattery.isNativeGBALength(length) || length == ClassicBattery.gbaClockedSize)),
              let data = try? Data(contentsOf: url), data.count == length,
              let payload = ClassicBattery.normalize(data, platform: platform, expectedSize: size) else { return nil }
        return (data, payload)
    }

    func classicBatterySize(for game: Game) throws -> Int {
        guard session == nil, game.platform.cable != nil, let name = game.platform.core else {
            throw StudioError("请先结束游戏，再采用联机存档。")
        }
        let reader = EReaderCartridge.isReader(game) ? try? paths.core(EReaderCartridge.coreName) : nil
        let enhanced = game.platform.romPlatform.optionalCoreName.flatMap { try? paths.core($0) }
        let core = try reader ?? enhanced ?? paths.core(name)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "Handheld Save Check \(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let model = game.gameBoyModel
        var error = [CChar](repeating: 0, count: 1024)
        let probe: OpaquePointer?
        if let option = model.coreOption {
            probe = rb_create_game_boy(core.path, game.url.path, paths.system.path, scratch.path,
                                       option, model == .superGameBoy, &error, error.count)
        } else {
            probe = rb_create(core.path, game.url.path, paths.system.path, scratch.path, &error, error.count)
        }
        guard let probe else { throw StudioError("无法检查「\(game.title)」的卡带存档。\(String(cString: error))") }
        defer { rb_destroy(probe) }
        let size = rb_memory_size(probe, 0)
        guard size > 0 else { throw StudioError("「\(game.title)」没有可采用的卡带存档。") }
        return size
    }

    func close() throws {
        stopDSLiveMicrophone()
        if inputReplayMode.isPlayback { try stopInputReplay() }
        // The recording destination can fail independently of the game's battery save.
        try flushMemory()
        if inputReplayMode == .recording { try stopInputRecording() }
        releaseSession()
    }

    func terminate() {
        try? stopThreeDSLiveCamera()
        do { try close() }
        catch { NSLog("Handheld Studio save failed at exit: %@", error.localizedDescription) }
    }

    func reset() {
        guard inputReplayMode == .idle, canChangeSpeed, let session else { return }
        stopMicrophone()
        setThreeDSAim(.zero)
        rb_reset(session)
        reapplyCheats(to: session)
        audio.clear()
        clearHistory()
    }

    func togglePause() {
        guard game != nil, canPause, inputReplayMode != .finished else { return }
        paused.toggle()
        keys.removeAll()
        pointerDown = false
        setThreeDSAim(.zero)
        stopMicrophone()
        audio.clear()
    }

    func setSpeed(_ value: Int) {
        guard inputReplayMode == .idle, canChangeSpeed, [1, 2, 4].contains(value), speed != value else { return }
        speed = value
        audio.clear()
    }

    @discardableResult
    func rewindOneCheckpoint() -> Bool {
        guard let session, supportsRewind else { return false }
        audio.clear()
        return stepBack(session)
    }

    func setTouch(_ point: CGPoint?, size: CGSize) {
        guard game?.platform == .ds || game?.platform == .threeDS,
              let point, size.width > 0, size.height > 0 else {
            pointerDown = false
            return
        }
        let x = min(1, max(0, point.x / size.width))
        let y = min(1, max(0, point.y / size.height))
        let displayWidth: CGFloat
        if game?.platform == .threeDS, let session {
            let frame = rb_frame(session)
            let scale = max(1, frame.height / 480)
            displayWidth = CGFloat(320 * scale) / CGFloat(max(400 * scale, frame.width))
        } else {
            displayWidth = 1
        }
        pointerX = Int16((x * 2 - 1) * 32764 * displayWidth)
        pointerY = Int16(50 + y * 32714)
        pointerDown = true
    }

    func releaseInput() {
        keys.removeAll()
        pointerDown = false
        holdFast = false
        holdRewind = false
        setThreeDSAim(.zero)
        stopMicrophone(includingLive: false)
    }

    func setThreeDSAim(_ position: CGPoint) {
        guard supportsThreeDSMotion, position.x.isFinite, position.y.isFinite else { return }
        let aim = CGPoint(x: max(-1, min(1, position.x)), y: max(-1, min(1, position.y)))
        guard aim != threeDSAim else { return }
        threeDSAim = aim
        updateThreeDSMotion()
    }

    func setThreeDSInverted(_ inverted: Bool) {
        guard supportsThreeDSMotion, inverted != threeDSInverted else { return }
        threeDSInverted = inverted
        updateThreeDSMotion()
    }

    private func updateThreeDSMotion() {
        guard let session else { return }
        let x = Double(threeDSAim.x)
        let y = Double(threeDSAim.y)
        let upright = threeDSInverted ? -1.0 : 1.0
        let gravity = 9.80665
        let roll = x * Double.pi / 6
        let pitch = y * Double.pi / 6
        let sample = RB3DSMotion(
            accelerationX: Float(upright * gravity * sin(roll) * cos(pitch)),
            accelerationY: Float(-upright * gravity * cos(roll) * cos(pitch)),
            accelerationZ: Float(gravity * sin(pitch)),
            angularX: Float(-2.4 * y), angularY: Float(2.4 * x), angularZ: 0
        )
        _ = rb_set_3ds_motion(session, sample)
    }

    func setThreeDSStereo(_ settings: ThreeDSStereoSettings) {
        guard game?.platform == .threeDS, let session, settings != threeDSStereo,
              let depth = UInt32(exactly: settings.depth), rb_set_3ds_stereo(session, settings.mode.coreMode, depth) else { return }
        pointerDown = false
        threeDSStereo = settings
    }

    func suspendInput(_ suspended: Bool) {
        inputSuspended = suspended
        if suspended { releaseInput() }
    }

    func useMicrophoneClip(_ url: URL?) throws {
        guard inputReplayMode == .idle, let session, supportsMicrophone else { return }
        let rate = rb_microphone_rate(session)
        let samples = try url.map { try MicrophoneClip.read($0, sampleRate: rate) } ?? []
        guard samples.withUnsafeBufferPointer({ rb_set_microphone_clip(session, $0.baseAddress, $0.count) }) else {
            throw StudioError("无法设置麦克风音频。")
        }
        stopMicrophone()
        microphoneClipSamples = samples
        microphoneClipDuration = url.map { _ in Double(samples.count) / Double(rate) }
        microphoneClipName = url?.lastPathComponent
    }

    func pulseMicrophone() {
        guard inputReplayMode == .idle, let session, supportsMicrophone, !paused, !rewinding, !inputSuspended,
              liveMicrophone == nil, !microphoneActive, microphoneFramesRemaining == 0 else { return }
        let duration = microphoneClipDuration ?? 1.5
        microphoneFramesRemaining = max(1, Int(ceil(duration * rb_fps(session))))
    }

    func startDSLiveMicrophone(_ source: (any DSLiveMicrophone)? = nil) async throws {
        guard let session, game?.platform == .ds, supportsMicrophone, liveMicrophone == nil,
              inputReplayMode == .idle, !paused, !rewinding, !inputSuspended else { return }
        let microphone = source ?? MacDSLiveMicrophone(sampleRate: rb_microphone_rate(session))
        let id = UUID()
        stopMicrophone()
        liveMicrophone = (id, microphone)
        dsLiveMicrophoneStarting = true
        do {
            try await microphone.start()
            guard liveMicrophone?.id == id else { return }
            guard rb_set_microphone_live(session, true) else { throw StudioError("当前 DS 内核无法启动实时麦克风。") }
            dsLiveMicrophoneStarting = false
            dsLiveMicrophoneActive = true
            status = nil
        } catch {
            guard liveMicrophone?.id == id else { return }
            stopDSLiveMicrophone()
            throw error
        }
    }

    func stopDSLiveMicrophone() {
        guard let microphone = liveMicrophone else { return }
        liveMicrophone = nil
        dsLiveMicrophoneStarting = false
        dsLiveMicrophoneActive = false
        if let session { _ = rb_set_microphone_live(session, false) }
        microphone.source.stop()
    }

    private func feedDSLiveMicrophone(in session: OpaquePointer) {
        guard dsLiveMicrophoneActive, let microphone = liveMicrophone else { return }
        do {
            let samples = try microphone.source.takeSamples()
            guard !samples.isEmpty else { return }
            guard samples.withUnsafeBufferPointer({ rb_push_microphone_live(session, $0.baseAddress, $0.count) }) else {
                throw StudioError("无法向 DS 麦克风送入实时音频。")
            }
        } catch {
            stopDSLiveMicrophone()
            status = error.localizedDescription
        }
    }

    private func stopMicrophone(includingLive: Bool = true) {
        if includingLive { stopDSLiveMicrophone() }
        microphoneHeld = false
        microphoneFramesRemaining = 0
        if microphoneActive {
            if let session { rb_set_microphone_pressed(session, false) }
            microphoneActive = false
        }
    }

    func saveSnapshot(_ slot: Int) throws {
        guard inputReplayMode == .idle, supportsSnapshots, let game, let session, let bytes = readState(session) else {
            throw StudioError("当前内核无法创建即时存档。")
        }
        let preview = video.frame.map { NSBitmapImageRep(cgImage: $0.full).representation(using: .png, properties: [:]) } ?? nil
        let snapshot = Snapshot(coreID: coreID, romID: romID, date: .now, bytes: bytes, preview: preview,
                                allowsThreeDSBackupSwitch: game.platform == .threeDS ? !usesThreeDSProgramOverrides : nil)
        let destination = slotURL(slot, game)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: destination, options: .atomic)
        refreshSlots()
        status = "已保存即时存档 \(slot)"
    }

    func loadSnapshot(_ slot: Int, alternateThreeDSBackup: Bool = false) throws {
        guard inputReplayMode == .idle, supportsSnapshots, let game, let session else { return }
        let accepted: Set<String> = alternateThreeDSBackup ? alternateThreeDSROMIDs : [romID]
        guard !accepted.isEmpty else { throw StudioError("请先在游戏库核对并切换同一份 3DS 备份。") }
        let location = slotURL(slot, game, alternateThreeDSBackup: alternateThreeDSBackup)
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: location))
        guard readableStateCoreIDs.contains(snapshot.coreID), accepted.contains(snapshot.romID),
              !alternateThreeDSBackup || snapshot.allowsThreeDSBackupSwitch != false else {
            throw StudioError("这个即时存档来自不同的游戏文件或内核构建。")
        }
        guard restoreState(snapshot.bytes, into: session) else {
            throw StudioError("内核未能载入这个即时存档。")
        }
        if let preview = snapshot.preview,
           let decoded = NSBitmapImageRep(data: preview)?.cgImage {
            populateVideo(decoded)
        }
        audio.clear()
        clearHistory()
        status = "已读取即时存档 \(slot)"
    }

    func exportSave(to url: URL, secondPlayer: Bool = false, includingGameBoyClock: Bool = false) throws {
        let id: UInt32 = secondPlayer ? 3 : 0
        guard !inputReplayMode.isPlayback, let session, let data = readMemory(session, id: id) else {
            throw StudioError("当前游戏没有可导出的游戏内存档。")
        }
        var output = batteryWithGBAClock(data, id: id, in: session)
        if includingGameBoyClock, supportsMBC3BatteryExchange,
           let native = readMemory(session, id: 1), native.count == ClassicRTC.Format.mgba.byteCount {
            let destination = url.resolvingSymlinksInPath()
            guard !memoryTargets.contains(where: { $0.url.resolvingSymlinksInPath() == destination }) else {
                throw StudioError("请将带卡带时钟的存档导出到另一个位置。")
            }
            guard let footer = ClassicRTC.exportMBC3Footer(native) else {
                throw StudioError("无法导出 Game Boy 卡带时钟。")
            }
            output.append(footer)
        }
        try output.write(to: url, options: .atomic)
    }

    func setThreeDSCameraImage(_ image: ThreeDSCameraImage?) throws {
        guard let session, rb_3ds_camera_supported(session) else {
            throw StudioError("当前游戏会话无法使用 3DS 相机。")
        }
        try updateThreeDSCamera(in: session, pixels: image?.pixels)
        cancelThreeDSLiveCamera()
        threeDSLiveCameraError = nil
        threeDSCameraImage = image
    }

    func startThreeDSLiveCamera(_ source: (any ThreeDSLiveCamera)? = nil) async throws {
        guard supportsThreeDSCamera else { throw StudioError("当前游戏会话无法使用 3DS 相机。") }
        guard liveCamera == nil else { return }
        let source = source ?? MacThreeDSLiveCamera()
        let id = UUID()
        liveCamera = (id, source)
        threeDSLiveCameraError = nil
        threeDSLiveCameraStarting = true
        do {
            try await source.start()
            guard liveCamera?.id == id, let session else { return }
            try updateThreeDSCamera(in: session, pixels: nil)
            threeDSCameraImage = nil
            lastLiveCameraFrame = ProcessInfo.processInfo.systemUptime
            threeDSLiveCameraActive = true
            threeDSLiveCameraStarting = false
        } catch {
            guard liveCamera?.id == id else { return }
            cancelThreeDSLiveCamera()
            throw error
        }
    }

    func stopThreeDSLiveCamera() throws {
        let wasActive = threeDSLiveCameraActive
        cancelThreeDSLiveCamera()
        if wasActive, let session { try updateThreeDSCamera(in: session, pixels: nil) }
    }

    private func cancelThreeDSLiveCamera() {
        guard let liveCamera else { return }
        liveCamera.source.stop()
        self.liveCamera = nil
        threeDSLiveCameraStarting = false
        threeDSLiveCameraActive = false
        threeDSCameraPreview.image = nil
    }

    private func updateThreeDSCamera(in session: OpaquePointer, pixels: Data?) throws {
        let accepted = if let pixels {
            pixels.withUnsafeBytes { bytes in
                rb_set_3ds_camera_frame(session, bytes.bindMemory(to: UInt8.self).baseAddress,
                                       UInt32(ThreeDSCameraImage.width), UInt32(ThreeDSCameraImage.height),
                                       ThreeDSCameraImage.stride)
            }
        } else {
            rb_set_3ds_camera_frame(session, nil, 0, 0, 0)
        }
        guard accepted else { throw StudioError("无法更新 3DS 相机画面。") }
    }

    private func updateThreeDSLiveCamera(in session: OpaquePointer) {
        guard threeDSLiveCameraActive, let liveCamera else { return }
        let now = ProcessInfo.processInfo.systemUptime
        do {
            if let frame = try liveCamera.source.takeFrame() {
                try updateThreeDSCamera(in: session, pixels: frame.pixels)
                threeDSCameraPreview.image = frame.preview
                lastLiveCameraFrame = now
            } else if now - lastLiveCameraFrame > 5 {
                throw StudioError("Mac 相机未传来画面。可以在相机面板中重新开启。")
            }
        } catch {
            try? stopThreeDSLiveCamera()
            threeDSLiveCameraError = error.localizedDescription
            status = error.localizedDescription
        }
    }

    func pendingEReaderCards(player: Int) -> Int {
        guard let session, let port = UInt32(exactly: player) else { return -1 }
        return Int(rb_ereader_pending(session, port))
    }

    func queueEReaderCards(_ cards: [EReaderCard], player: Int) throws {
        guard let session, let port = UInt32(exactly: player), !cards.isEmpty else { return }
        let pending = pendingEReaderCards(player: player)
        guard pending >= 0 else { throw StudioError("这个窗口没有可用的 e-Reader。") }
        guard cards.count <= EReaderCard.capacity - pending else {
            throw StudioError("读卡器队列剩余 \(EReaderCard.capacity - pending) 条，要继续加入，请先扫描一部分。")
        }
        let sizes = cards.map(\.bytes.count)
        let bytes = cards.reduce(into: Data()) { $0.append($1.bytes) }
        let queued = bytes.withUnsafeBytes { buffer in
            rb_ereader_queue(session, port, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count,
                             sizes, sizes.count)
        }
        guard queued else { throw StudioError("无法将点码加入 e-Reader。") }
        status = "已加入 \(cards.count) 条点码。请在 e-Reader 界面开始扫描。"
    }

    func importSave(from url: URL) throws {
        guard inputReplayMode == .idle, canChangeSpeed, let session, let game else { return }
        guard let target = memoryTargets.first(where: { $0.id == 0 })?.url,
              let previous = readMemory(session, id: 0) else {
            throw StudioError("当前游戏没有可导入的卡带存档。")
        }
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        let file = url.resolvingSymlinksInPath()
        let source = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let isDS = game.platform == .ds
        guard source.isRegularFile == true, let length = source.fileSize else {
            throw StudioError("请选择有效的卡带存档。")
        }
        let acceptsGBAClock = game.platform == .gba && previous.count == ClassicBattery.gbaLinkSize
        let gbaWithClock = acceptsGBAClock && length == ClassicBattery.gbaClockedSize
        let gbWithClock = supportsMBC3BatteryExchange && ClassicRTC.mbc3FooterSizes.contains(length - previous.count)
        guard isDS ? (1...DSSaveImport.maximumFileSize).contains(length)
            : (length == previous.count || gbaWithClock || gbWithClock) else {
            throw StudioError("存档大小与当前游戏不匹配。")
        }
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count == length else { throw StudioError("存档文件大小已变更，请重新选择。") }
        if supportsMBC3BatteryExchange {
            let clock = gbWithClock ? ClassicRTC.importMBC3Footer(Data(bytes.dropFirst(previous.count))) : nil
            if gbWithClock, clock == nil {
                throw StudioError("无法读取这个存档中的 Game Boy 卡带时钟。")
            }
            try importGameBoyBattery(Data(bytes.prefix(previous.count)), clock: clock, target: target, game: game)
            return
        }
        let data: Data
        if isDS {
            data = try DSSaveImport.decode(bytes, expectedSize: previous.count)
        } else {
            guard let decoded = ClassicBattery.normalize(bytes, platform: game.platform, expectedSize: previous.count) else {
                throw StudioError("存档大小与当前游戏不匹配。")
            }
            data = decoded
        }
        let imported = acceptsGBAClock ? bytes : data

        try flushMemory()
        let backup = target.deletingLastPathComponent().appendingPathComponent("Before import.sav")
        if incompatibleMemory.contains(0), FileManager.default.fileExists(atPath: target.path) {
            // Keep the original on-disk bytes even when the core rejected their size.
            try Data(contentsOf: target, options: .mappedIfSafe).write(to: backup, options: .atomic)
        } else {
            let checkpoint = lastWritten[0] ?? batteryWithGBAClock(previous, id: 0, in: session)
            try checkpoint.write(to: backup, options: .atomic)
        }
        guard copyMemory(data, id: 0, into: session) else {
            throw StudioError("无法导入这个存档。")
        }
        do {
            try imported.write(to: target, options: .atomic)
        } catch {
            _ = copyMemory(previous, id: 0, into: session)
            throw error
        }
        incompatibleMemory.remove(0)
        lastWritten[0] = imported
        reset()
        if acceptsGBAClock {
            updateGBABatteryClock(ClassicBattery.gbaClock(in: imported), id: 0, in: session, resetMissingClock: true)
        }
        // melonDS copies live cartridge RAM back to its frontend buffer during reset.
        // Seed the imported bytes again before its next frame installs that buffer.
        if isDS, !copyMemory(data, id: 0, into: session) {
            incompatibleMemory.insert(0)
            throw StudioError("存档已写入。请退出并重新启动游戏以读取新存档。")
        }
        status = "已导入存档，旧存档已备份。"
    }

    private func importGameBoyBattery(_ battery: Data, clock: Data?, target: URL, game: Game) throws {
        guard let clockTarget = memoryTargets.first(where: { $0.id == 1 })?.url,
              let lock = saveProfileAccess.first else {
            throw StudioError("无法访问 Game Boy 卡带时钟。")
        }
        try flushMemory()
        let wasPaused = paused
        let previousSpeed = speed
        do {
            try GameBoyBatteryImport(battery: target, clock: clockTarget).replace(battery: battery, clock: clock) {
                // mGBA reads the RTC footer while loading its battery, before the first guest frame.
                releaseSession()
                try open(game, retainedGBSaveLock: lock)
            }
        } catch {
            if session == nil, !(error is GameBoyBatteryImport.RecoveryRequired) {
                try? open(game, retainedGBSaveLock: lock)
            }
            paused = wasPaused
            setSpeed(previousSpeed)
            throw error
        }
        paused = wasPaused
        setSpeed(previousSpeed)
        status = clock == nil ? "已导入存档，旧存档与时钟已备份。" : "已导入存档和卡带时钟，旧存档与时钟已备份。"
    }

    func screenshot(to url: URL) throws {
        guard let image = video.frame?.full,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw StudioError("当前没有可保存的画面。")
        }
        try png.write(to: url, options: .atomic)
    }

    func setGameBoyPrinterConnected(_ connected: Bool) throws {
        guard let session, supportsGameBoyPrinter else { throw StudioError("这个游戏会话无法连接打印机。") }
        guard gameBoyPrinterConnected != connected else { return }
        guard rb_set_game_boy_printer(session, connected) else {
            throw StudioError("无法更改打印机连接。")
        }
        gameBoyPrinterConnected = connected
        printerContinuation = false
    }

    func exportGameBoyPrint(_ print: GameBoyPrint, to url: URL) throws {
        guard let png = NSBitmapImageRep(cgImage: print.image).representation(using: .png, properties: [:]) else {
            throw StudioError("无法生成打印图像。")
        }
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        try png.write(to: url, options: .atomic)
    }

    private func collectPrinterOutput(_ session: OpaquePointer) {
        var strip = rb_game_boy_printer_strip(session)
        while let pixels = strip.pixels {
            let width = Int(strip.width)
            let height = Int(strip.height)
            let top = Int(strip.topMargin)
            let bottom = Int(strip.bottomMargin)
            if width == Self.printerWidth {
                appendPrinterStrip(Data(bytes: pixels, count: width * height), top: top, bottom: bottom)
            }
            rb_consume_game_boy_printer_strip(session)
            strip = rb_game_boy_printer_strip(session)
        }
    }

    private func appendPrinterStrip(_ rows: Data, top: Int, bottom: Int) {
        let width = Self.printerWidth
        let stripSize = rows.count + (top + bottom) * width
        let continuing = printerContinuation && top == 0 && !gameBoyPrints.isEmpty &&
            printerPaper.count + stripSize <= Self.printerPageRows * width
        var paper = continuing ? printerPaper : Data()
        paper.append(Data(repeating: 255, count: top * width))
        paper.append(rows)
        paper.append(Data(repeating: 255, count: bottom * width))
        guard let provider = CGDataProvider(data: paper as CFData),
              let image = CGImage(width: width, height: paper.count / width, bitsPerComponent: 8,
                                  bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            status = "无法显示打印图像。"
            return
        }
        printerPaper = paper
        printerContinuation = bottom == 0
        if continuing, let previous = gameBoyPrints.last {
            gameBoyPrints[gameBoyPrints.count - 1] = GameBoyPrint(id: previous.id, image: image)
        } else {
            if gameBoyPrints.count == Self.printerPageLimit { gameBoyPrints.removeFirst() }
            gameBoyPrints.append(GameBoyPrint(id: UUID(), image: image))
        }
    }

    func saveCheats(_ updated: [GameCheat]) throws {
        guard inputReplayMode == .idle, let session, let cheatFile, supportsCheats else {
            throw StudioError("当前游戏模式无法使用作弊码。")
        }
        let entries = try validatedCheats(updated, for: session)
        guard entries != cheats else { return }
        let storage = cheatFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(entries)
        do {
            try applyCheats(entries, to: session)
            try data.write(to: cheatFile, options: .atomic)
        } catch {
            reapplyCheats(to: session)
            throw error
        }
        cheats = entries
        clearHistory()
    }

    private func loadCheats(for session: OpaquePointer) {
        guard let cheatFile, FileManager.default.fileExists(atPath: cheatFile.path) else { return }
        do {
            let size = try cheatFile.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= 2 * 1024 * 1024 else { throw StudioError("作弊码文件过大。") }
            let previous = try JSONDecoder().decode([GameCheat].self, from: Data(contentsOf: cheatFile))
            let entries = try validatedCheats(previous, for: session)
            try applyCheats(entries, to: session)
            cheats = entries
        } catch {
            _ = rb_clear_cheats(session)
            status = "无法载入作弊码。\(error.localizedDescription)"
        }
    }

    private func validatedCheats(_ entries: [GameCheat], for session: OpaquePointer) throws -> [GameCheat] {
        guard entries.count <= GameCheat.maximumEntries, Set(entries.map(\.id)).count == entries.count else {
            throw StudioError("请检查作弊码列表。每款游戏最多可保存 \(GameCheat.maximumEntries) 条。")
        }
        return try entries.map { entry in
            var cleaned = entry
            cleaned.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned.code = entry.code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...80).contains(cleaned.name.count) else {
                throw StudioError("每条作弊码需要一个 1 至 80 个字符的名称。")
            }
            guard !cleaned.code.utf8.contains(0),
                  cleaned.code.withCString({ rb_cheat_code_is_valid(session, $0) }) else {
                throw StudioError("请检查「\(cleaned.name)」的代码格式。")
            }
            return cleaned
        }
    }

    private func applyCheats(_ entries: [GameCheat], to session: OpaquePointer) throws {
        guard rb_clear_cheats(session) else { throw StudioError("内核无法清除作弊码。") }
        for (index, entry) in entries.filter(\.enabled).enumerated() {
            guard entry.code.withCString({ rb_set_cheat(session, UInt32(index), true, $0) }) else {
                throw StudioError("内核无法设置「\(entry.name)」。")
            }
        }
    }

    private func reapplyCheats(to session: OpaquePointer) {
        guard supportsCheats else { return }
        do { try applyCheats(cheats, to: session) }
        catch { status = error.localizedDescription }
    }

    func startRecording(to url: URL) throws {
        let (session, image) = try recordingSource()
        let movie = try GameplayRecorder(destination: url, width: image.width, height: image.height,
                                         framesPerSecond: rb_fps(session), sampleRate: rb_audio(session).sampleRate)
        beginRecording(.mp4(movie), format: .mp4)
    }

    func startGIFRecording(to url: URL) throws {
        let (session, image) = try recordingSource()
        let gif = try GameplayGIFRecorder(destination: url, width: image.width, height: image.height,
                                          framesPerSecond: rb_fps(session))
        beginRecording(.gif(gif), format: .gif)
    }

    private func recordingSource() throws -> (OpaquePointer, CGImage) {
        guard inputReplayMode == .idle, recordingState == .idle, let session, let image = video.frame?.full else {
            throw StudioError("请等待画面显示或上一次录像保存完成。")
        }
        return (session, image)
    }

    private func beginRecording(_ capture: ActiveRecording, format: RecordingFormat) {
        recorder = capture
        recordingFormat = format
        recordingError = nil
        recordingState = .recording
    }

    func stopRecording(whenFinished: (() -> Void)? = nil) {
        if recordingState == .idle {
            whenFinished?()
            return
        }
        if let whenFinished { recordingCompletions.append(whenFinished) }
        guard let recorder else { return }
        self.recorder = nil
        let format = recordingFormat
        recordingState = .finishing
        recorder.finish { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recordingState = .idle
                switch result {
                case .success(let url):
                    let name = format == .gif ? "GIF" : "录像"
                    self.status = "\(name) 已保存到 \(url.lastPathComponent)"
                case .failure(let error): self.recordingError = error.localizedDescription
                }
                let completions = self.recordingCompletions
                self.recordingCompletions.removeAll()
                completions.forEach { $0() }
            }
        }
    }

    func startInputRecording(to url: URL) throws {
        let session = try idleInputReplaySession()
        let checkpoint = try captureInputReplayCheckpoint(session)
        let replay = try InputReplay(coreID: coreID, romID: inputReplayIdentity(), initialState: checkpoint.state,
                                     initialMemory: checkpoint.memory)
        if game?.platform == .ds { _ = rb_set_ds_host_clock(session, false) }
        inputRecording = InputRecording(at: url, replay: replay, previousSpeed: checkpoint.speed)
        prepareInputReplay()
        inputReplayMode = .recording
        status = nil
    }

    func stopInputRecording() throws {
        guard let inputRecording else { return }
        if inputRecording.replay.frameCount > 0 {
            inputRecording.replay.finalFrameDigest = inputReplayPictureDigest()
            try inputRecording.replay.write(to: inputRecording.url)
            status = "回放已保存到 \(inputRecording.url.lastPathComponent)"
        } else {
            status = "还没有录到游戏输入。"
        }
        finishInputRecording(inputRecording)
    }

    func playInputReplay(from url: URL) throws {
        let session = try idleInputReplaySession()
        let replay = try InputReplay.read(from: url)
        guard acceptsInputReplayCore(replay.coreID), replay.romID == (try inputReplayIdentity()) else {
            throw StudioError("此回放需要相同的游戏文件、内核版本和运行设置。")
        }
        let checkpoint = try captureInputReplayCheckpoint(session)
        guard replay.initialMemory.count == checkpoint.memory.count,
              replay.initialMemory.allSatisfy({ checkpoint.memory[$0.key]?.count == $0.value.count }) else {
            throw StudioError("回放中的卡带存档与当前游戏不匹配。")
        }
        try flushMemory()
        let start = InputReplayCheckpoint(state: replay.initialState, memory: replay.initialMemory,
                                          picture: nil, paused: paused, speed: 1)
        if let dsPaths {
            try startIsolatedDSPlayback(start, returningTo: checkpoint, paths: dsPaths)
        } else if !restoreInputReplayCheckpoint(start, into: session) {
            guard restoreInputReplayCheckpoint(checkpoint, into: session) else {
                releaseSession()
                throw StudioError("无法恢复原来的游戏进度。已保留开始回放前的游戏内存档。")
            }
            throw StudioError("内核未能载入回放的起始存档。")
        }
        inputPlayback = InputPlayback(cursor: replay.makeCursor(), expectedDigest: replay.finalFrameDigest,
                                      checkpoint: checkpoint)
        prepareInputReplay()
        inputReplayFrameCount = replay.frameCount
        inputReplayMode = .playing
        status = nil
    }

    func stopInputReplay() throws {
        guard let inputPlayback, let session else { return }
        let restored: Bool
        if let dsPaths, dsPlaybackFolder != nil {
            restored = restoreOriginalDSSession(inputPlayback.checkpoint, paths: dsPaths)
        } else {
            restored = restoreInputReplayCheckpoint(inputPlayback.checkpoint, into: session)
        }
        guard restored else {
            releaseSession()
            throw StudioError("无法恢复原来的游戏进度。已保留开始回放前的游戏内存档。")
        }
        self.inputPlayback = nil
        prepareInputReplay()
        speed = inputPlayback.checkpoint.speed
        paused = inputPlayback.checkpoint.paused
        inputReplayMode = .idle
        status = "已返回原来的游戏进度。"
    }

    func advanceOneFrame(input: InputReplay.Frame? = nil) {
        guard let session, supportsInputReplay, paused, inputReplayMode != .finished else { return }
        runFrames(session, controllers: activeControllers, multiplier: 1, stepping: true, input: input)
    }

    private func finishInputRecording(_ recording: InputRecording) {
        if let session, game?.platform == .ds {
            _ = rb_set_ds_host_clock(session, game?.dsClock == .mac)
        }
        inputRecording = nil
        inputReplayMode = .idle
        inputReplayFrame = 0
        inputReplayFrameCount = 0
        speed = recording.previousSpeed
        releaseInput()
        audio.clear()
    }

    private func idleInputReplaySession() throws -> OpaquePointer {
        guard let session, supportsInputReplay, inputReplayMode == .idle, recordingState == .idle else {
            throw StudioError("当前游戏或运行模式无法使用输入回放。")
        }
        return session
    }

    private func acceptsInputReplayCore(_ recordedID: String) -> Bool {
        if recordedID == coreID { return true }
        guard game?.platform == .ds else { return false }
        let compatible = dsResolution == .native ? Self.dsSoftwareReplayIDs : Self.dsOpenGLReplayIDs
        return compatible.contains(coreID) && compatible.contains(recordedID)
    }

    private func inputReplayIdentity() throws -> String {
        let codes = try JSONEncoder().encode(cheats.filter(\.enabled).map(\.code))
        return [romID, inputReplaySystemID, SHA256.hash(data: codes).description].joined(separator: "/")
    }

    private func captureInputReplayCheckpoint(_ session: OpaquePointer) throws -> InputReplayCheckpoint {
        stopMicrophone()
        guard let state = readState(session) else { throw StudioError("内核无法保存回放的起始状态。") }
        var memory: [UInt32: Data] = [:]
        for (id, _) in memoryTargets where rb_memory_size(session, id) > 0 {
            guard let bytes = readMemory(session, id: id) else { throw StudioError("无法读取当前的卡带存档。") }
            memory[id] = bytes
        }
        return InputReplayCheckpoint(state: state, memory: memory, picture: video.frame, paused: paused, speed: speed)
    }

    private func restoreInputReplayCheckpoint(_ checkpoint: InputReplayCheckpoint, into session: OpaquePointer) -> Bool {
        guard restoreState(checkpoint.state, into: session) else { return false }
        for (id, bytes) in checkpoint.memory {
            guard copyMemory(bytes, id: id, into: session) else { return false }
        }
        videoSequence = nil
        video.frame = checkpoint.picture
        return true
    }

    private func startIsolatedDSPlayback(_ start: InputReplayCheckpoint,
                                         returningTo checkpoint: InputReplayCheckpoint, paths: DSPaths) throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "handheld-replay-\(UUID().uuidString)",
                                                       directoryHint: .isDirectory)
        let temporary = DSPaths(core: paths.core, system: folder.appending(path: "System"),
                                saves: folder.appending(path: "Saves"), resolution: paths.resolution,
                                customDNS: paths.customDNS)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        dsPlaybackFolder = folder
        // Closing the live core commits any pending firmware or virtual SD writes before the copy.
        destroyCoreSession()
        do {
            try copyDSReplayTree(from: paths.system, to: temporary.system)
            try files.createDirectory(at: temporary.saves, withIntermediateDirectories: false)
            let virtualCards = paths.saves.appending(path: "melonDS DS", directoryHint: .isDirectory)
            if files.fileExists(atPath: virtualCards.path) {
                try copyDSReplayTree(from: virtualCards, to: temporary.saves.appending(path: "melonDS DS"))
            }
            try openDSCheckpoint(start, paths: temporary, hostClock: false)
        } catch {
            guard restoreOriginalDSSession(checkpoint, paths: paths) else {
                releaseSession()
                throw StudioError("无法恢复原来的游戏进度。已保留开始回放前的游戏内存档。")
            }
            throw error
        }
    }

    private func copyDSReplayTree(from source: URL, to destination: URL) throws {
        // A core may write firmware or a virtual SD image independently of the frontend.
        // Do not allow a link in the clone to redirect writes to a live file.
        let files = FileManager.default
        try files.copyItem(at: source, to: destination)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey]
        guard try destination.resourceValues(forKeys: keys).isSymbolicLink == false else {
            throw StudioError("DS 运行资料包含链接，无法隔离回放。")
        }
        for path in try files.subpathsOfDirectory(atPath: destination.path) {
            guard try destination.appending(path: path).resourceValues(forKeys: keys).isSymbolicLink == false else {
                throw StudioError("DS 运行资料包含链接，无法隔离回放。")
            }
        }
    }

    private func openDSCheckpoint(_ checkpoint: InputReplayCheckpoint, paths: DSPaths, hostClock: Bool) throws {
        guard let game else { throw StudioError("DS 游戏未启动。") }
        var error = [CChar](repeating: 0, count: 1024)
        guard let session = makeDSSession(game, paths: paths, error: &error) else {
            throw StudioError(String(cString: error))
        }
        self.session = session
        _ = rb_set_ds_host_clock(session, hostClock)
        // Restore before the first run. melonDS installs the restored SRAM buffer when
        // the next frame begins, so opening a checkpoint does not execute any guest code.
        guard restoreInputReplayCheckpoint(checkpoint, into: session) else {
            throw StudioError("DS 内核未能载入回放的即时存档。")
        }
        if supportsCheats { try applyCheats(cheats, to: session) }
    }

    private func restoreOriginalDSSession(_ checkpoint: InputReplayCheckpoint, paths: DSPaths) -> Bool {
        destroyCoreSession()
        removeDSPlaybackFolder()
        do {
            try openDSCheckpoint(checkpoint, paths: paths, hostClock: game?.dsClock == .mac)
            guard let session else { return false }
            return microphoneClipSamples.isEmpty || microphoneClipSamples.withUnsafeBufferPointer {
                rb_set_microphone_clip(session, $0.baseAddress, $0.count)
            }
        } catch { return false }
    }

    private func destroyCoreSession() {
        if let session { rb_destroy(session) }
        session = nil
    }

    private func removeDSPlaybackFolder() {
        if let dsPlaybackFolder { try? FileManager.default.removeItem(at: dsPlaybackFolder) }
        dsPlaybackFolder = nil
    }

    private func prepareInputReplay() {
        releaseInput()
        clearHistory()
        audio.clear()
        speed = 1
        inputReplayFrame = 0
        inputReplayFrameCount = 0
    }

    private func inputReplayPictureDigest() -> Data? {
        guard let image = video.frame?.full, let pixels = image.dataProvider?.data else { return nil }
        var digest = SHA256()
        let shape = [UInt32(image.width).littleEndian, UInt32(image.height).littleEndian]
        shape.withUnsafeBytes { digest.update(bufferPointer: $0) }
        digest.update(data: pixels as Data)
        return Data(digest.finalize())
    }

    private func completeInputPlayback() {
        paused = true
        audio.clear()
        inputReplayMode = .finished
        if let expected = inputPlayback?.expectedDigest {
            status = inputReplayPictureDigest() == expected
                ? "回放完成，最后一帧一致。"
                : "回放完成，最后一帧与录制时不同。"
        } else {
            status = "回放完成。"
        }
    }

    private var incompatibleMemory = Set<UInt32>()
    private struct GBABatteryClock {
        let bytes: Data
        let loaded: Bool
    }
    private var gbaBatteryClocks: [UInt32: GBABatteryClock] = [:]

    private func updateGBABatteryClock(_ clock: Data?, id: UInt32, in session: OpaquePointer,
                                       preserveUnrecognized: Bool = true, resetMissingClock: Bool = false) {
        let player: UInt32 = id == 0 ? 0 : 1
        let applied = clock?.withUnsafeBytes { buffer in
            rb_load_gba_rtc_for_player(session, player, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
        } ?? false
        if resetMissingClock, !applied { _ = rb_load_gba_rtc_for_player(session, player, nil, 0) }
        gbaBatteryClocks[id] = applied || preserveUnrecognized ? clock.map { GBABatteryClock(bytes: $0, loaded: applied) } : nil
    }

    private func batteryWithGBAClock(_ payload: Data, id: UInt32, in session: OpaquePointer) -> Data {
        guard game?.platform == .gba, id == 0 || id == 3, payload.count == ClassicBattery.gbaLinkSize else { return payload }
        let imported = gbaBatteryClocks[id]
        if imported?.loaded != false {
            let player: UInt32 = id == 0 ? 0 : 1
            var clock = Data(count: ClassicBattery.gbaClockSize)
            if clock.withUnsafeMutableBytes({ rb_save_gba_rtc_for_player(session, player, $0.baseAddress, $0.count) }) {
                return ClassicBattery.gbaSave(payload, clock: clock)
            }
        }
        return ClassicBattery.gbaSave(payload, clock: imported?.bytes)
    }

    private func flushMemory() throws {
        guard let session, !inputReplayMode.isPlayback else { return }
        for (id, url) in memoryTargets where !incompatibleMemory.contains(id) {
            guard let memory = readMemory(session, id: id) else { continue }
            var data = memory
            if game?.platform == .gba, id == 0 || id == 3, memory.count == ClassicBattery.gbaLinkSize,
               let size = lastWritten[id]?.count, size < memory.count,
               let native = ClassicBattery.normalize(memory, platform: .gba, expectedSize: size) {
                data = native
            }
            data = batteryWithGBAClock(data, id: id, in: session)
            if data != lastWritten[id] {
                try data.write(to: url, options: .atomic)
                lastWritten[id] = data
            }
        }
        lastSave = .now
    }

    private func releaseSession() {
        timer?.invalidate()
        timer = nil
        stopRecording()
        audio.stop()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        stopDSLiveMicrophone()
        cancelThreeDSLiveCamera()
        destroyCoreSession()
        removeDSPlaybackFolder()
        dsPaths = nil
        snapshotUpdateID = nil
        snapshotDSNetworkID = nil
        alternateThreeDSROMIDs = []
        usesThreeDSProgramOverrides = false
        inputReplaySystemID = ""
        inputRecording = nil
        inputPlayback = nil
        inputReplayMode = .idle
        inputReplayFrame = 0
        inputReplayFrameCount = 0
        linkedGame = nil
        linkedByInfrared = false
        linkedByGBAWireless = false
        linkedEReader = false
        saveProfileAccess.removeAll()
        dsLinkRole = nil
        dsResolution = .native
        dsNetworkDNS = nil
        gameBoyModel = .automatic
        threeDSResolution = .native
        threeDSTexturePackActive = false
        supportsMBC3BatteryExchange = false
        game = nil
        supportsSnapshots = false
        cheats = []
        cheatFile = nil
        video.frame = nil
        slots = []
        alternateThreeDSSlots = []
        microphoneClipDuration = nil
        microphoneClipSamples = []
        microphoneClipName = nil
        gameBoyPrinterConnected = false
        pocketWalkerAttached = false
        gameBoyPrints = []
        threeDSCameraImage = nil
        threeDSLiveCameraError = nil
        threeDSStereo = ThreeDSStereoSettings()
        threeDSAim = .zero
        threeDSInverted = false
        printerPaper = Data()
        printerContinuation = false
        suspendInput(false)
        releaseInput()
        clearHistory()
        incompatibleMemory.removeAll()
        gbaBatteryClocks.removeAll()
        memoryTargets.removeAll()
        paused = false
        framesPerSecond = 0
    }

    private func startTimer() {
        guard let session else { return }
        let fps = max(1, rb_fps(session))
        let timer = Timer(timeInterval: 1 / fps, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.001
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let session else { return }
        updateThreeDSLiveCamera(in: session)
        if !paused {
            let controllers = activeControllers
            let controller = controllers.first
            let fast = inputReplayMode == .idle && canChangeSpeed &&
                (holdFast || controller?.rightTrigger.isPressed == true)
            let back = supportsRewind && (holdRewind || controller?.leftTrigger.isPressed == true)
            if rewinding != back {
                rewinding = back
                if back { stopMicrophone() }
                audio.clear()
            }
            if back {
                rewindTick += 1
                if rewindTick % 6 == 1 { _ = stepBack(session) }
                return
            }
            rewindTick = 0
            let multiplier = fast ? max(2, speed) : speed
            runFrames(session, controllers: controllers, multiplier: multiplier)
        }
        let now = Date()
        let interval = now.timeIntervalSince(timingStart)
        if interval >= 1 {
            framesPerSecond = Int((Double(frameNumber - timingFrame) / interval).rounded())
            timingFrame = frameNumber
            timingStart = now
        }
        if !inputReplayMode.isPlayback && now.timeIntervalSince(lastSave) > 4 {
            do { try flushMemory() }
            catch {
                status = "保存失败：\(error.localizedDescription)"
                lastSave = .now
            }
        }
    }

    private var activeControllers: [GCExtendedGamepad] {
        if inputSuspended { return [] }
        let controllers = GCController.controllers().compactMap(\.extendedGamepad)
        guard let dsLinkRole else { return controllers }
        if controllers.count >= 2 { return [controllers[dsLinkRole - 1]] }
        return NSApp.isActive ? controllers : []
    }

    private func runFrames(_ session: OpaquePointer, controllers: [GCExtendedGamepad], multiplier: Int,
                           stepping: Bool = false, input: InputReplay.Frame? = nil) {
        let controller = controllers.first
        let live = input ?? InputReplay.Frame(buttons: buttons(controller, mapping: keysToButtons),
                                             touchX: pointerX, touchY: pointerY,
                                             touchDown: pointerDown)
        rb_set_fast_forward(session, multiplier > 1)
        if linkedGame != nil {
            rb_set_second_input(session, buttons(controllers.dropFirst().first, mapping: secondPlayerKeys))
        }
        setAnalog(session, controller: controller, buttons: live.buttons)
        let microphoneAvailable = supportsMicrophone && inputReplayMode == .idle
        if microphoneAvailable { feedDSLiveMicrophone(in: session) }
        let microphoneHeld = microphoneAvailable && NSApp?.isActive == true && !inputSuspended &&
            (self.microphoneHeld || controller?.leftThumbstickButton?.isPressed == true)
        for _ in 0..<multiplier {
            let frame = inputPlayback?.cursor.next() ?? live
            if let inputRecording, inputRecording.replay.frameCount >= InputReplay.maximumFrames {
                do { try stopInputRecording() }
                catch {
                    paused = true
                    status = error.localizedDescription
                }
                return
            }
            rb_set_input(session, frame.buttons, frame.touchX, frame.touchY, frame.touchDown)
            if microphoneAvailable && !dsLiveMicrophoneActive {
                let active = microphoneHeld || microphoneFramesRemaining > 0
                rb_set_microphone_pressed(session, active)
                if active != microphoneActive { microphoneActive = active }
                if microphoneFramesRemaining > 0 { microphoneFramesRemaining -= 1 }
            }
            guard rb_run(session) else {
                let message = rb_error(session).map { String(cString: $0) } ?? "内核运行时出错。"
                paused = true
                stopMicrophone()
                stopRecording()
                if inputReplayMode == .playing { inputReplayMode = .finished }
                status = message
                return
            }
            if gameBoyPrinterConnected { collectPrinterOutput(session) }
            if !stepping && !muted && multiplier == 1 {
                let chunk = rb_audio(session)
                if let samples = chunk.samples, chunk.frames > 0 {
                    audio.enqueue(samples, frames: chunk.frames)
                }
            }
            if let inputRecording, inputRecording.replay.append(frame) {
                inputReplayFrame = inputRecording.replay.frameCount
            } else if inputPlayback != nil {
                inputReplayFrame += 1
            }
            frameNumber += 1
            let checkpointInterval = game?.platform == .ds ? 30 : 20
            if supportsRewind && frameNumber % checkpointInterval == 0 { recordHistory(session) }
        }
        updateFrame(session)
        if inputPlayback?.cursor.remainingFrames == 0 { completeInputPlayback() }
        if multiplier == 1, let recorder, let image = video.frame?.full {
            let continuing: Bool
            switch recorder {
            case .mp4(let movie):
                let chunk = rb_audio(session)
                continuing = movie.append(frame: image, audio: chunk.samples, audioFrames: chunk.frames)
            case .gif(let gif):
                continuing = gif.append(frame: image)
            }
            if !continuing { stopRecording() }
        }
    }

    private func updateFrame(_ session: OpaquePointer, force: Bool = false) {
        let frame = rb_frame(session)
        guard force || videoSequence != frame.sequence,
              let pixels = frame.pixels,
              frame.width > 0, frame.height > 0,
              frame.stride >= Int(frame.width) * 4 else { return }
        let data = Data(bytes: pixels, count: Int(frame.height) * frame.stride)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: Int(frame.width), height: Int(frame.height),
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: frame.stride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return }
        videoSequence = frame.sequence
        populateVideo(image)
    }

    private func populateVideo(_ image: CGImage) {
        let linkHeight = game?.platform.cable == .gameBoy ? 144 : 160
        let linkWidth = game?.platform.cable == .gameBoy ? 160 : 240
        let threeDSScale = image.height / 480
        if linkedGame != nil, image.height == linkHeight, image.width == linkWidth * 2 {
            let first = image.cropping(to: CGRect(x: 0, y: 0, width: linkWidth, height: linkHeight))
            let second = image.cropping(to: CGRect(x: linkWidth, y: 0, width: linkWidth, height: linkHeight))
            video.frame = VideoFrame(full: image, top: first, touch: second)
        } else if game?.platform == .ds, (256...1024).contains(image.width), image.width.isMultiple(of: 256),
                  image.height == image.width / 256 * 384 {
            let screenHeight = image.height / 2
            let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: screenHeight))
            let touch = image.cropping(to: CGRect(x: 0, y: screenHeight, width: image.width, height: screenHeight))
            video.frame = VideoFrame(full: image, top: top, touch: touch)
        } else if game?.platform == .threeDS, threeDSScale > 0, image.height == 480 * threeDSScale,
                  image.width == 400 * threeDSScale || image.width == 800 * threeDSScale {
            let screenHeight = image.height / 2
            let touchWidth = 320 * threeDSScale
            let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: screenHeight))
            let touch = image.cropping(to: CGRect(x: (image.width - touchWidth) / 2, y: screenHeight,
                                                width: touchWidth, height: screenHeight))
            video.frame = VideoFrame(full: image, top: top, touch: touch)
        } else {
            video.frame = VideoFrame(full: image, top: nil, touch: nil)
        }
    }

    private func readState(_ session: OpaquePointer) -> Data? {
        let size = rb_state_size(session)
        guard size > 0, size <= 64 * 1024 * 1024 else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ rb_save_state(session, $0.baseAddress, size) }) else { return nil }
        return data
    }

    private func restoreState(_ state: Data, into session: OpaquePointer) -> Bool {
        stopMicrophone()
        return state.withUnsafeBytes { rb_load_state(session, $0.baseAddress, $0.count) }
    }

    private func readMemory(_ session: OpaquePointer, id: UInt32) -> Data? {
        let size = rb_memory_size(session, id)
        guard size > 0, size <= 64 * 1024 * 1024 else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ rb_read_memory(session, id, $0.baseAddress, size) }) else { return nil }
        return data
    }

    private func copyMemory(_ data: Data, id: UInt32, into session: OpaquePointer) -> Bool {
        data.withUnsafeBytes { rb_write_memory(session, id, $0.baseAddress, $0.count) }
    }

    private func recordHistory(_ session: OpaquePointer) {
        guard let state = readState(session), state.count <= 64 * 1024 * 1024 else { return }
        let compressed = state.count > 1024 * 1024 ? try? (state as NSData).compressed(using: .lz4) : nil
        let point = RewindPoint(data: (compressed as Data?) ?? state, compressed: compressed != nil)
        history.append(point)
        historySize += point.data.count
        while history.count > 36 || historySize > 64 * 1024 * 1024 {
            historySize -= history.removeFirst().data.count
        }
        if historyAvailable != !history.isEmpty { historyAvailable = !history.isEmpty }
    }

    private func stepBack(_ session: OpaquePointer) -> Bool {
        guard let point = history.popLast() else { return false }
        if history.isEmpty { historyAvailable = false }
        historySize -= point.data.count
        let decoded = point.compressed ? (try? (point.data as NSData).decompressed(using: .lz4)) as Data? : point.data
        guard let state = decoded else { return false }
        guard restoreState(state, into: session) else {
            clearHistory()
            return false
        }
        rb_set_input(session, 0, 0, 0, false)
        guard rb_run(session) else { return false }
        updateFrame(session, force: true)
        return true
    }

    private func clearHistory() {
        history.removeAll()
        historySize = 0
        historyAvailable = false
        rewinding = false
    }

    private func installInputMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, self.game != nil, !self.inputSuspended, !event.modifierFlags.contains(.command),
                      !(event.window?.firstResponder is NSTextView) else { return false }
                let key = event.keyCode
                let playerTwo = self.linkedGame != nil && self.secondPlayerKeys[key] != nil
                let speedKey = self.inputReplayMode == .idle && self.canChangeSpeed && (key == 48 || key == 51)
                let microphoneKey = self.inputReplayMode == .idle && key == 46 && self.supportsMicrophone
                guard speedKey || playerTwo || microphoneKey || self.keysToButtons[key] != nil else { return false }
                let pressed = event.type == .flagsChanged ? event.modifierFlags.contains(.shift) : event.type == .keyDown
                if key == 48 { self.holdFast = pressed }
                else if key == 51 { self.holdRewind = pressed }
                else if microphoneKey { self.microphoneHeld = pressed && !self.paused && !self.rewinding }
                else if pressed { self.keys.insert(key) }
                else { self.keys.remove(key) }
                return true
            }
            return consumed ? nil : event
        }
    }

    private func setAnalog(_ session: OpaquePointer, controller: GCExtendedGamepad?, buttons: UInt16) {
        guard game?.platform == .threeDS else { return }
        let left = controller?.leftThumbstick
        let right = controller?.rightThumbstick
        let leftX = left?.xAxis.value ?? 0
        let leftY = -(left?.yAxis.value ?? 0)
        let keyX = Float(Int((buttons >> 7) & 1) - Int((buttons >> 6) & 1))
        let keyY = Float(Int((buttons >> 5) & 1) - Int((buttons >> 4) & 1))
        func axis(_ value: Float) -> Int16 { Int16(min(1, max(-1, value)) * 32767) }
        rb_set_analog(session, axis(abs(leftX) > 0.12 ? leftX : keyX), axis(abs(leftY) > 0.12 ? leftY : keyY),
                      axis(right?.xAxis.value ?? 0), axis(-(right?.yAxis.value ?? 0)))
    }

    private func buttons(_ controller: GCExtendedGamepad?, mapping: [UInt16: Int]) -> UInt16 {
        var result: UInt16 = 0
        for key in keys {
            if let button = mapping[key] { result |= 1 << button }
        }
        if let controller {
            let ports = [
                controller.buttonB, controller.buttonY, controller.buttonOptions, controller.buttonMenu,
                controller.dpad.up, controller.dpad.down, controller.dpad.left, controller.dpad.right,
                controller.buttonA, controller.buttonX, controller.leftShoulder, controller.rightShoulder,
            ]
            for (index, button) in ports.enumerated() where button?.isPressed == true {
                result |= 1 << index
            }
            if controller.leftThumbstick.yAxis.value > 0.4 { result |= 1 << 4 }
            if controller.leftThumbstick.yAxis.value < -0.4 { result |= 1 << 5 }
            if controller.leftThumbstick.xAxis.value < -0.4 { result |= 1 << 6 }
            if controller.leftThumbstick.xAxis.value > 0.4 { result |= 1 << 7 }
        }
        return result
    }

    private func slotURL(_ slot: Int, _ game: Game, alternateThreeDSBackup: Bool = false) -> URL {
        let folder: URL
        let isCompressed = ThreeDSFile.compressedExtensions.contains(game.url.pathExtension.lowercased())
        if game.platform == .ds, game.dsSaveProfile != nil {
            let profile = paths.dsBatteryDirectory(game)
            folder = game.slot2.map { profile.appending(path: "Slot-2/\($0.id.uuidString)") } ?? profile
        } else if game.platform == .threeDS, isCompressed != alternateThreeDSBackup {
            folder = paths.gameDirectory(game).appending(path: "Compressed States", directoryHint: .isDirectory)
        } else {
            folder = game.slot2.map { paths.slot2Directory(game, cartridge: $0) } ?? paths.gameDirectory(game)
        }
        let states: URL
        if let update = snapshotUpdateID {
            states = folder.appending(path: "3DS Update States/\(update)", directoryHint: .isDirectory)
        } else if let model = gameBoyModel.stateKey {
            states = folder.appending(path: "Game Boy States/\(model)", directoryHint: .isDirectory)
        } else if let network = snapshotDSNetworkID {
            states = folder.appending(path: "DS Network States/\(network)", directoryHint: .isDirectory)
        } else {
            states = folder
        }
        return states.appendingPathComponent("Slot \(slot).state")
    }

    private func refreshSlots() {
        guard supportsSnapshots, let game else {
            slots = []
            alternateThreeDSSlots = []
            return
        }
        slots = snapshotPreviews(for: game, acceptedROMs: [romID], alternateThreeDSBackup: false)
        alternateThreeDSSlots = snapshotPreviews(for: game, acceptedROMs: alternateThreeDSROMIDs,
                                                alternateThreeDSBackup: true)
    }

    private func snapshotPreviews(for game: Game, acceptedROMs: Set<String>,
                                  alternateThreeDSBackup: Bool) -> [SnapshotSlot] {
        guard !acceptedROMs.isEmpty else { return [] }
        return (1...3).compactMap { i in
            let url = slotURL(i, game, alternateThreeDSBackup: alternateThreeDSBackup)
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(SnapshotPreview.self, from: data),
                  acceptedROMs.contains(snapshot.romID), readableStateCoreIDs.contains(snapshot.coreID),
                  !alternateThreeDSBackup || snapshot.allowsThreeDSBackupSwitch != false else { return nil }
            return SnapshotSlot(id: i, date: snapshot.date, preview: snapshot.preview.flatMap(NSImage.init(data:)))
        }
    }
}

import Foundation
import ModernPlatforms
import ROMCatalog

enum Platform: String, CaseIterable, Codable, Identifiable {
    case gb, gbc, gba, ds, threeDS, switchConsole

    var id: String { rawValue }

    var name: String {
        switch self {
        case .gb: return "Game Boy"
        case .gbc: return "Game Boy Color"
        case .gba: return "Game Boy Advance"
        case .ds: return "Nintendo DS"
        case .threeDS: return "Nintendo 3DS"
        case .switchConsole: return "Nintendo Switch"
        }
    }

    var shortName: String {
        switch self {
        case .gb: return "GB"
        case .gbc: return "GBC"
        case .gba: return "GBA"
        case .ds: return "DS"
        case .threeDS: return "3DS"
        case .switchConsole: return "Switch"
        }
    }

    var icon: String {
        switch self {
        case .gb, .gbc: return "rectangle.portrait"
        case .gba: return "rectangle.roundedtop"
        case .ds, .threeDS: return "rectangle.split.1x2"
        case .switchConsole: return "gamecontroller"
        }
    }

    var modern: ModernPlatform? {
        switch self {
        case .threeDS: return .nintendo3DS
        case .switchConsole: return .nintendoSwitch
        default: return nil
        }
    }

    var core: String? {
        romPlatform.coreName
    }

    var supportsCartridgePatches: Bool {
        switch self {
        case .gb, .gbc, .gba, .ds: true
        case .threeDS, .switchConsole: false
        }
    }

    var cable: LinkCable? {
        switch self {
        case .gb, .gbc: .gameBoy
        case .gba: .gameBoyAdvance
        default: nil
        }
    }

    var romPlatform: ROMPlatform {
        switch self {
        case .gb: .gb
        case .gbc: .gbc
        case .gba: .gba
        case .ds: .nds
        case .threeDS: .threeDS
        case .switchConsole: .switchConsole
        }
    }

    static func detect(_ url: URL) -> Self? {
        if let classic = ROMPlatform.detectClassic(at: url) {
            switch classic {
            case .gb: return .gb
            case .gbc: return .gbc
            case .gba: return .gba
            case .nds: return .ds
            case .threeDS: return .threeDS
            case .switchConsole: return .switchConsole
            }
        }
        switch ModernPlatform.detect(url) {
        case .nintendoDS: return .ds
        case .nintendo3DS: return .threeDS
        case .nintendoSwitch: return .switchConsole
        case nil: return nil
        }
    }
}

enum LinkCable {
    case gameBoy, gameBoyAdvance

    var title: String {
        switch self {
        case .gameBoy: "GB／GBC 联机线"
        case .gameBoyAdvance: "GBA 联机线"
        }
    }

    var coreName: String {
        switch self {
        case .gameBoy: "sameboy_libretro.dylib"
        case .gameBoyAdvance: "mgba_splitscreen_libretro.dylib"
        }
    }

    var saveFolder: String {
        switch self {
        case .gameBoy: "GB Link"
        case .gameBoyAdvance: "GBA Link"
        }
    }
}

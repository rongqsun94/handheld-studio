import Foundation

enum GameBoyModel: String, Codable, CaseIterable, Identifiable {
    case automatic
    case gameBoy
    case gameBoyColor
    case superGameBoy
    case superGameBoyWithoutBorder

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "自动"
        case .gameBoy: "Game Boy"
        case .gameBoyColor: "Game Boy Color"
        case .superGameBoy: "Super Game Boy（带边框）"
        case .superGameBoyWithoutBorder: "Super Game Boy（无边框）"
        }
    }

    var coreOption: String? {
        switch self {
        case .automatic: nil
        case .gameBoy: "Game Boy"
        case .gameBoyColor: "Game Boy Color"
        case .superGameBoy, .superGameBoyWithoutBorder: "Super Game Boy"
        }
    }

    var stateKey: String? { self == .automatic ? nil : rawValue }

    static func available(for game: Game) -> [Self] {
        guard game.platform == .gb || game.platform == .gbc,
              let file = try? FileHandle(forReadingFrom: game.url) else { return [.automatic] }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 0x150), header.count == 0x150 else { return [.automatic] }
        if header[0x143] == 0xC0 { return [.automatic, .gameBoyColor] }
        if header[0x146] == 0x03, header[0x14B] == 0x33 { return allCases }
        return [.automatic, .gameBoy, .gameBoyColor]
    }
}

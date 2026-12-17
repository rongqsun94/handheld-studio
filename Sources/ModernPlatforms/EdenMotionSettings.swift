import Foundation
import ROMCatalog

public struct EdenMotionSettings: Sendable {
    public enum Controller: Int, CaseIterable, Sendable {
        case handheld = 4
        case joyConLeft = 2
        case joyConRight = 3
        case pokeBallPlus = 6
    }

    public let port: UInt16
    public let controller: Controller
    public let isSupportPlay: Bool

    public init(port: UInt16, controller: Controller) {
        self.init(port: port, controller: controller, isSupportPlay: false)
    }

    public static func supportPlay(port: UInt16) -> Self {
        .init(port: port, controller: .joyConLeft, isSupportPlay: true)
    }

    private init(port: UInt16, controller: Controller, isSupportPlay: Bool) {
        self.port = port
        self.controller = controller
        self.isSupportPlay = isSupportPlay
    }

    func applying(to ini: String, perGame: Bool = false) -> String {
        var lines = ini.components(separatedBy: .newlines)
        let handheld = controller == .handheld
        let controllerType = String(controller.rawValue)
        let primaryMotion = motionMapping(pad: 0)
        EdenINI.edit(&lines, section: "Controls") { section in
            var settings = [
                "motion_enabled": "true",
                "player_0_connected": String(!handheld),
                "player_0_type": controllerType,
                "player_0_motionleft": primaryMotion,
                "player_0_motionright": primaryMotion,
                "player_8_connected": String(handheld)
            ]
            if handheld {
                settings["player_8_type"] = controllerType
                settings["player_8_motionleft"] = primaryMotion
                settings["player_8_motionright"] = primaryMotion
            }
            if isSupportPlay {
                settings = supportBindings(perGame: perGame)
            } else if controller == .pokeBallPlus {
                settings = pokeBallBindings(perGame: perGame)
            }
            if !perGame {
                settings["udp_input_servers"] = "127.0.0.1:\(port)"
                settings["enable_udp_controller"] = "true"
            }
            var changes = Self.explicitValues(settings)
            if perGame { changes[#"motion_enabled\use_global"#] = "false" }
            if handheld { Self.keepHandheldBindings(from: section, changes: &changes, perGame: perGame) }
            Self.replace(changes, in: &section)
        }
        EdenINI.edit(&lines, section: "System") { section in
            var changes = Self.explicitValues(["use_docked_mode": handheld ? "0" : "1"])
            if perGame { changes[#"use_docked_mode\use_global"#] = "false" }
            Self.replace(changes, in: &section)
        }
        return lines.joined(separator: "\n")
    }

    // Eden uses the loopback IPv4 address, port and DSU pad slot as its motion device ID.
    private func motionMapping(pad: Int) -> String {
        #""engine:cemuhookudp,guid:0000000000000000000000007f000001,port:\#(port),pad:\#(pad),motion:0""#
    }

    private static func inheritedPlayerSettings() -> [String: String] {
        var settings = ["motion_enabled": "true"]
        for player in 0..<10 {
            // An empty name makes a per-game file inherit the temporary global player.
            settings["player_\(player)_profile_name"] = "\"\""
        }
        return settings
    }

    private func pokeBallBindings(perGame: Bool) -> [String: String] {
        var settings = Self.inheritedPlayerSettings()
        guard !perGame else { return settings }

        for player in 0..<10 { settings["player_\(player)_connected"] = String(player == 0) }
        settings["player_0_type"] = String(Controller.pokeBallPlus.rawValue)
        for side in ["left", "right"] { settings["player_0_motion\(side)"] = motionMapping(pad: 0) }
        let buttons = ["a": 88, "b": 90] // The stick press uses X and the top button uses Z.
        for button in Self.switchButtons {
            settings["player_0_button_\(button)"] = "\"\(Self.keyboard(buttons[button] ?? 0))\""
        }
        settings["player_0_lstick"] = Self.stick(up: 87, down: 83, left: 65, right: 68)
        settings["player_0_rstick"] = #""[empty]""#
        return settings
    }

    private func supportBindings(perGame: Bool) -> [String: String] {
        var settings = Self.inheritedPlayerSettings()
        guard !perGame else { return settings }

        for player in 0..<10 { settings["player_\(player)_connected"] = String(player < 2) }
        settings["player_0_type"] = String(Controller.joyConLeft.rawValue)
        settings["player_1_type"] = String(Controller.joyConRight.rawValue)
        for player in 0..<2 {
            settings["player_\(player)_motionleft"] = motionMapping(pad: player)
            settings["player_\(player)_motionright"] = motionMapping(pad: player)
            for button in Self.switchButtons {
                let code = Self.supportButtonKeys[player][button] ?? 0
                settings["player_\(player)_button_\(button)"] = "\"\(Self.keyboard(code))\""
            }
        }
        settings["player_0_lstick"] = Self.stick(up: 87, down: 83, left: 65, right: 68) // WASD
        settings["player_0_rstick"] = #""[empty]""#
        settings["player_1_lstick"] = #""[empty]""#
        settings["player_1_rstick"] = Self.stick(up: 0x0100_0013, down: 0x0100_0015,
                                                       left: 0x0100_0012, right: 0x0100_0014)
        return settings
    }

    private static let switchButtons = ["a", "b", "x", "y", "lstick", "rstick", "l", "r", "zl", "zr", "plus", "minus",
                                        "dleft", "dup", "dright", "ddown", "slleft", "srleft", "home", "screenshot",
                                        "slright", "srright"]

    private static let supportButtonKeys: [[String: Int]] = [
        // Left Joy-Con. D-pad C/F/B/V, shoulders Q/E, rails 1/2, Minus R, stick G.
        ["dleft": 67, "dup": 70, "dright": 66, "ddown": 86, "l": 81, "zl": 69,
         "slleft": 49, "srleft": 50, "minus": 82, "lstick": 71],
        // Right Joy-Con. Face L/K/I/J, shoulders O/P, rails 9/0, Plus U, stick H.
        ["a": 76, "b": 75, "x": 73, "y": 74, "r": 79, "zr": 80,
         "slright": 57, "srright": 48, "plus": 85, "rstick": 72]
    ]

    private static func keyboard(_ key: Int) -> String { "engine:keyboard,code:\(key),toggle:0" }

    private static func stick(up: Int, down: Int, left: Int, right: Int) -> String {
        let controls = [("up", up), ("down", down), ("left", left), ("right", right), ("modifier", 0)]
        let directions = controls.map { name, code in
            let nested = keyboard(code).replacingOccurrences(of: ",", with: "$1")
                .replacingOccurrences(of: ":", with: "$0")
            return "\(name):\(nested)"
        }
        return "\"engine:analog_from_button,\(directions.joined(separator: ",")),modifier_scale:0.500000\""
    }

    private static func keepHandheldBindings(from section: [String], changes: inout [String: String], perGame: Bool) {
        let values = Dictionary(section.compactMap(EdenINI.entry).map { ($0.key.lowercased(), $0.value) },
                                uniquingKeysWith: { _, latest in latest })
        let handheldConfigured = values["player_8_type"] == "4" && values[#"player_8_type\default"#] == "false"
        let handheldProfile = values["player_8_profile_name"]?.replacingOccurrences(of: "\"", with: "") ?? ""
        guard !handheldConfigured || (perGame && handheldProfile.isEmpty) else { return }
        if perGame, handheldProfile.isEmpty {
            changes["player_8_profile_name"] = values["player_0_profile_name"]
        }

        // Eden stores handheld bindings in slot 8. Carry the Player 1 bindings over when
        // slot 8 has not already been configured for handheld play.
        for (key, value) in values where key.hasPrefix("player_0_") {
            let binding = key.dropFirst("player_0_".count)
            if binding.hasPrefix("button_") || binding.hasPrefix("lstick") || binding.hasPrefix("rstick") {
                changes["player_8_\(binding)"] = value
            }
        }
    }

    private static func explicitValues(_ settings: [String: String]) -> [String: String] {
        var values = settings
        for key in settings.keys { values["\(key)\\default"] = "false" }
        return values
    }

    private static func replace(_ values: [String: String], in section: inout [String]) {
        section.removeAll { line in
            guard let key = EdenINI.entry(in: line)?.key.lowercased() else { return false }
            return values[key] != nil
        }
        for (key, value) in values.sorted(by: { $0.key < $1.key }) {
            section.append("\(key)=\(value)")
        }
    }

    struct GameConfigurations {
        private let name: String
        private let titleFamily: UInt64?

        init(game: URL, keys: URL, selectedTitleID: UInt64?) {
            name = game.lastPathComponent
            let titleID = selectedTitleID ?? (SwitchStandaloneProgram.titleID(for: game)
                ?? (try? SwitchDLCArchive.baseTitleID(game, keys: keys))).flatMap { UInt64($0, radix: 16) }
            titleFamily = titleID.map { $0 & ~0x1FFF }
        }

        func contains(_ file: URL) -> Bool {
            let stem = file.deletingPathExtension().lastPathComponent
            if stem == name { return true }
            guard stem.count == 16, let id = UInt64(stem, radix: 16) else { return false }
            // If Studio cannot read the title, the engine may still identify it at boot.
            return titleFamily == nil || id & ~0x1FFF == titleFamily
        }
    }
}

enum EdenMotionConfigurationIssue: LocalizedError {
    case invalidPort
    case portableProfile

    var errorDescription: String? {
        switch self {
        case .invalidPort: "无法为 Eden 启动虚拟体感服务。"
        case .portableProfile: "当前 Eden 正在使用便携资料目录。请用常规版 Eden 启动虚拟体感。"
        }
    }
}

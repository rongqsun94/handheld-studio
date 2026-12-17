import Foundation
import Testing
@testable import ModernPlatforms

@Test
func edenRightJoyConUsesTheRightMotionInputAndPreservesNativeButtonMappings() {
    let native = #"""
    [Controls]
    motion_enabled=false
    motion_enabled\default=true
    player_0_button_a="engine:keyboard,toggle:0,code:65"
    player_0_motionright="engine:keyboard,toggle:0,code:56"
    player_1_connected=true
    udp_input_servers=127.0.0.1:26760
    [System]
    use_docked_mode=0
    """#
    let result = EdenMotionSettings(port: 43210, controller: .joyConRight).applying(to: native)
    let mapping = #""engine:cemuhookudp,guid:0000000000000000000000007f000001,port:43210,pad:0,motion:0""#
    #expect(result.contains("player_0_motionright=\(mapping)"))
    #expect(result.contains("player_0_motionleft=\(mapping)"))
    #expect(result.contains(#"player_0_motionright\default=false"#))
    #expect(result.contains("player_0_type=3"))
    #expect(result.contains("player_0_connected=true"))
    #expect(result.contains("player_8_connected=false"))
    #expect(result.contains("use_docked_mode=1"))
    #expect(result.contains("udp_input_servers=127.0.0.1:43210"))
    #expect(result.contains(#"player_0_button_a="engine:keyboard,toggle:0,code:65""#))
    #expect(result.contains("player_1_connected=true"))
    #expect(!result.contains("26760"))
    #expect(!result.contains(#"motion_enabled\default=true"#))
}

@Test
func edenLeftJoyConRoutesTheVirtualSensorThroughTheDockedPlayerOneProfile() {
    let native = #"""
    [Controls]
    player_0_type=0
    player_0_type\default=true
    player_0_button_dleft="engine:keyboard,code:65"
    player_0_motionleft="engine:keyboard,code:56"
    player_8_connected=true
    [System]
    use_docked_mode=0
    """#
    let result = EdenMotionSettings(port: 43210, controller: .joyConLeft).applying(to: native)
    let mapping = #""engine:cemuhookudp,guid:0000000000000000000000007f000001,port:43210,pad:0,motion:0""#
    #expect(result.contains("player_0_motionleft=\(mapping)"))
    #expect(result.contains(#"player_0_motionleft\default=false"#))
    #expect(result.contains("player_0_type=2"))
    #expect(result.contains(#"player_0_type\default=false"#))
    #expect(result.contains("player_0_connected=true"))
    #expect(result.contains("player_8_connected=false"))
    #expect(result.contains("use_docked_mode=1"))
    #expect(result.contains(#"player_0_button_dleft="engine:keyboard,code:65""#))
}

@Test
func edenHandheldUsesSlotEightAndCarriesOverThePlayerOneCustomBindings() {
    let native = #"""
    [Controls]
    player_0_profile_name="My Gamepad"
    player_0_button_a="engine:sdl,button:1"
    player_0_button_a\default=false
    player_8_button_a="engine:keyboard,code:67"
    motion_enabled\use_global=true
    [System]
    use_docked_mode\use_global=true
    use_docked_mode=1
    """#
    let settings = EdenMotionSettings(port: 45321, controller: .handheld)
    let result = settings.applying(to: native, perGame: true)
    #expect(result.contains("player_0_connected=false"))
    #expect(result.contains("player_8_connected=true"))
    #expect(result.contains("player_8_type=4"))
    #expect(result.contains(#"player_8_type\default=false"#))
    #expect(result.contains(#"player_8_profile_name="My Gamepad""#))
    #expect(result.contains(#"player_8_button_a="engine:sdl,button:1""#))
    #expect(result.contains(#"player_8_button_a\default=false"#))
    #expect(result.contains(#"player_8_motionleft="engine:cemuhookudp,guid:0000000000000000000000007f000001,port:45321,pad:0,motion:0""#))
    #expect(result.contains("use_docked_mode=0"))
    #expect(result.contains(#"motion_enabled\use_global=false"#))
    #expect(result.contains(#"use_docked_mode\use_global=false"#))
    #expect(!result.contains("udp_input_servers"))

    let configured = native.replacingOccurrences(of: "[Controls]", with: #"""
    [Controls]
    player_8_type=4
    player_8_type\default=false
    player_8_profile_name="My Handheld"
    """#)
    let preserved = settings.applying(to: configured, perGame: true)
    #expect(preserved.contains(#"player_8_button_a="engine:keyboard,code:67""#))
    #expect(preserved.contains(#"player_8_profile_name="My Handheld""#))
}

@Test
func edenMotionUsesOnlyTheTemporaryConfigurationAndCanShareItWithAnUpdate() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "EdenMotionProfileTest-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let configuration = root.appending(path: "Config", directoryHint: .isDirectory)
    let original = configuration.appending(path: "eden", directoryHint: .isDirectory)
    let application = root.appending(path: "Apps/eden.app", directoryHint: .isDirectory)
    let game = root.appending(path: "Probe.nro")
    let native = "[Controls]\nplayer_0_profile_name=Original\nmotion_enabled=false\n"
    let profiles = ["qt-config.ini", "custom/Probe.nro.ini", "custom/0100000000008000.ini",
                    "custom/0100000000900000.ini", "input/Original.ini"]
    for path in profiles {
        let file = original.appending(path: path)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try native.write(to: file, atomically: true, encoding: .utf8)
    }

    let settings = EdenMotionSettings(port: 46321, controller: .joyConRight)
    let environment = ["XDG_CONFIG_HOME": configuration.path]
    let motionOnly = try EdenUpdateSession.create(for: nil, game: game, application: application,
                                                  environment: environment, motion: settings)
    defer { try? files.removeItem(at: motionOnly.directory) }
    let motionINI = motionOnly.configuration.appending(path: "eden/qt-config.ini")
    let global = try String(contentsOf: motionINI, encoding: .utf8)
    #expect(global.contains("udp_input_servers=127.0.0.1:46321"))
    #expect(!global.contains("[DisabledAddOns]"))

    let combined = try EdenUpdateSession.create(for: .init(titleID: 0x0100000000008000, package: nil), game: game,
                                                 application: application, environment: environment, motion: settings)
    defer { try? files.removeItem(at: combined.directory) }
    let overlay = combined.configuration.appending(path: "eden", directoryHint: .isDirectory)
    for path in profiles {
        let generated = try String(contentsOf: overlay.appending(path: path), encoding: .utf8)
        #expect(try String(contentsOf: original.appending(path: path), encoding: .utf8) == native)
        switch path {
        case "qt-config.ini":
            #expect(generated.contains("[DisabledAddOns]"))
            #expect(generated.contains("udp_input_servers=127.0.0.1:46321"))
        case "custom/Probe.nro.ini", "custom/0100000000008000.ini":
            #expect(generated.contains("player_0_profile_name=Original"))
            #expect(generated.contains("player_0_type=3"))
            #expect(generated.contains(#"motion_enabled\use_global=false"#))
        default:
            #expect(generated == native)
        }
    }
}

@Test
func edenRenderScaleCombinesWithMotionAndBaseSelectionWithoutChangingNativeSettings() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "EdenGraphicsSession-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let configuration = root.appending(path: "Config", directoryHint: .isDirectory)
    let nativeGame = configuration.appending(path: "eden/custom/0100000000008000.ini")
    let nativeGlobal = configuration.appending(path: "eden/qt-config.ini")
    try files.createDirectory(at: nativeGame.deletingLastPathComponent(), withIntermediateDirectories: true)
    let gameSettings = "[Renderer]\nresolution_setup=3\nscaling_filter=2\n[Controls]\nmotion_enabled=false\n"
    let globalSettings = "[Renderer]\nresolution_setup=6\n"
    try gameSettings.write(to: nativeGame, atomically: true, encoding: .utf8)
    try globalSettings.write(to: nativeGlobal, atomically: true, encoding: .utf8)

    let session = try EdenUpdateSession.create(for: .init(titleID: 0x0100000000008000, package: nil),
        game: root.appending(path: "Probe.nsp"), application: root.appending(path: "Apps/eden.app"),
        environment: ["XDG_CONFIG_HOME": configuration.path],
        motion: .init(port: 46321, controller: .handheld), renderScale: .triple)
    defer { try? files.removeItem(at: session.directory) }

    let custom = try String(contentsOf: session.configuration.appending(path: "eden/custom/0100000000008000.ini"),
                            encoding: .utf8)
    let global = try String(contentsOf: session.configuration.appending(path: "eden/qt-config.ini"), encoding: .utf8)
    #expect(custom.contains("resolution_setup=7"))
    #expect(custom.contains(#"resolution_setup\use_global=false"#))
    #expect(custom.contains("scaling_filter=2"))
    #expect(custom.contains("motion_enabled=true"))
    #expect(global.contains("resolution_setup=6"))
    #expect(global.contains("[DisabledAddOns]"))
    #expect(try String(contentsOf: nativeGame, encoding: .utf8) == gameSettings)
    #expect(try String(contentsOf: nativeGlobal, encoding: .utf8) == globalSettings)
}

@Test
func edenSupportPlayMapsTwoIndependentJoyConsThroughTheTemporaryConfiguration() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "EdenSupportPlay-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let original = root.appending(path: "Config/eden", directoryHint: .isDirectory)
    let global = original.appending(path: "qt-config.ini")
    let custom = original.appending(path: "custom/Party.nro.ini")
    try files.createDirectory(at: custom.deletingLastPathComponent(), withIntermediateDirectories: true)
    let native = #"""
    [Controls]
    player_0_profile_name=Original
    player_1_profile_name=OtherController
    player_2_connected=true
    player_2_profile_name=Gamepad
    player_0_button_dleft="engine:keyboard,code:76,toggle:0"
    player_1_button_a="engine:keyboard,code:67,toggle:0"
    player_8_connected=true
    motion_enabled=false
    [System]
    use_docked_mode=0
    """#
    try native.write(to: global, atomically: true, encoding: .utf8)
    try native.write(to: custom, atomically: true, encoding: .utf8)
    let motion = EdenMotionSettings.supportPlay(port: 43210)
    let session = try EdenUpdateSession.create(for: nil, game: root.appending(path: "Party.nro"),
        application: root.appending(path: "Apps/eden.app"),
        environment: ["XDG_CONFIG_HOME": original.deletingLastPathComponent().path], motion: motion)
    defer { try? files.removeItem(at: session.directory) }
    let temporary = try String(contentsOf: session.configuration.appending(path: "eden/qt-config.ini"), encoding: .utf8)
    let perGame = try String(contentsOf: session.configuration.appending(path: "eden/custom/Party.nro.ini"), encoding: .utf8)
    let expected = ["player_0_type=2", "player_1_type=3", "player_0_connected=true", "player_1_connected=true",
                    "player_2_connected=false", "player_8_connected=false", "udp_input_servers=127.0.0.1:43210",
                    "use_docked_mode=1"]
    for value in expected { #expect(temporary.contains(value)) }
    #expect(temporary.contains(#"player_0_motionleft="engine:cemuhookudp,guid:0000000000000000000000007f000001,port:43210,pad:0,motion:0""#))
    #expect(temporary.contains(#"player_1_motionright="engine:cemuhookudp,guid:0000000000000000000000007f000001,port:43210,pad:1,motion:0""#))
    #expect(temporary.contains(#"player_0_button_dleft="engine:keyboard,code:67,toggle:0""#))
    #expect(temporary.contains(#"player_1_button_a="engine:keyboard,code:76,toggle:0""#))
    #expect(temporary.contains(#"player_0_button_a="engine:keyboard,code:0,toggle:0""#))
    #expect(temporary.contains(#"player_1_button_dleft="engine:keyboard,code:0,toggle:0""#))
    #expect(temporary.contains(#"player_0_lstick="engine:analog_from_button,up:engine$0keyboard$1code$087"#))
    #expect(temporary.contains(#"player_1_rstick="engine:analog_from_button,up:engine$0keyboard$1code$016777235"#))
    #expect(temporary.contains(#"player_0_rstick="[empty]""#))
    #expect(temporary.contains(#"player_1_lstick="[empty]""#))
    for player in 0..<3 {
        let cleared = "player_\(player)_profile_name=\"\""
        #expect(temporary.contains(cleared))
        #expect(perGame.contains(cleared))
    }
    #expect(perGame.contains(#"use_docked_mode\use_global=false"#))
    #expect(perGame.contains(#"motion_enabled\use_global=false"#))
    #expect(!perGame.contains("udp_input_servers"))
    #expect(try String(contentsOf: global, encoding: .utf8) == native)
    #expect(try String(contentsOf: custom, encoding: .utf8) == native)
}

@Test
func edenPokeBallPlusStagesOnePalmaControllerWithoutChangingNativeProfiles() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: "EdenPalma-\(UUID())", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let folder = root.appending(path: "Config/eden", directoryHint: .isDirectory)
    let global = folder.appending(path: "qt-config.ini")
    let custom = folder.appending(path: "custom/Palma.nro.ini")
    let unrelated = folder.appending(path: "custom/Other.nro.ini")
    try files.createDirectory(at: custom.deletingLastPathComponent(), withIntermediateDirectories: true)
    let native = #"""
    [Controls]
    player_0_profile_name=Original
    player_0_type=3
    player_1_connected=true
    player_8_connected=true
    player_0_button_r="engine:keyboard,code:79,toggle:0"
    [System]
    use_docked_mode=0
    """#
    for path in [global, custom, unrelated] { try native.write(to: path, atomically: true, encoding: .utf8) }

    let motion = EdenMotionSettings(port: 43279, controller: .pokeBallPlus)
    let session = try EdenUpdateSession.create(for: nil, game: root.appending(path: "Palma.nro"),
        application: root.appending(path: "Apps/eden.app"), environment: ["XDG_CONFIG_HOME": folder.deletingLastPathComponent().path],
        motion: motion)
    defer { try? files.removeItem(at: session.directory) }

    let staged = session.configuration.appending(path: "eden")
    let settings = try String(contentsOf: staged.appending(path: "qt-config.ini"), encoding: .utf8)
    let game = try String(contentsOf: staged.appending(path: "custom/Palma.nro.ini"), encoding: .utf8)
    #expect(settings.contains("player_0_type=6"))
    #expect(settings.contains("player_0_connected=true"))
    for player in 1..<10 { #expect(settings.contains("player_\(player)_connected=false")) }
    #expect(settings.contains(#"player_0_button_a="engine:keyboard,code:88,toggle:0""#))
    #expect(settings.contains(#"player_0_button_b="engine:keyboard,code:90,toggle:0""#))
    #expect(settings.contains(#"player_0_button_r="engine:keyboard,code:0,toggle:0""#))
    #expect(settings.contains(#"up:engine$0keyboard$1code$087"#))
    #expect(settings.contains(#"right:engine$0keyboard$1code$068"#))
    #expect(settings.contains("udp_input_servers=127.0.0.1:43279"))
    #expect(settings.contains("port:43279,pad:0,motion:0"))
    #expect(settings.contains("use_docked_mode=1"))
    let inherit = #"player_0_profile_name="""#
    #expect(settings.contains(inherit))
    #expect(game.contains(inherit))
    #expect(game.contains(#"motion_enabled\use_global=false"#))
    #expect(game.contains(#"use_docked_mode\use_global=false"#))
    #expect(!game.contains("udp_input_servers"))
    for original in [global, custom, unrelated, staged.appending(path: "custom/Other.nro.ini")] {
        #expect(try String(contentsOf: original, encoding: .utf8) == native)
    }
}

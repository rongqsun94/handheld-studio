import GameController

/// Translates host inputs into the digital joypad and stacked-screen pointer values expected by libretro.
public enum ControllerInputMapper {
    public static func buttons<Keys: Sequence>(for pressedKeys: Keys, mapping: [Keys.Element: RetroButton]) -> UInt16
    where Keys.Element: Hashable {
        var result: UInt16 = 0
        for key in pressedKeys {
            if let button = mapping[key] { result |= button.mask }
        }
        return result
    }

    public static func buttons(from controller: GCExtendedGamepad?) -> UInt16 {
        guard let controller else { return 0 }
        let inputs: [(RetroButton, GCControllerButtonInput?)] = [
            (.b, controller.buttonB), (.y, controller.buttonY),
            (.select, controller.buttonOptions), (.start, controller.buttonMenu),
            (.up, controller.dpad.up), (.down, controller.dpad.down),
            (.left, controller.dpad.left), (.right, controller.dpad.right),
            (.a, controller.buttonA), (.x, controller.buttonX),
            (.l, controller.leftShoulder), (.r, controller.rightShoulder),
        ]
        var result: UInt16 = 0
        for (button, input) in inputs where input?.isPressed == true {
            result |= button.mask
        }
        return addingStickDirections(to: result, x: controller.leftThumbstick.xAxis.value,
                                     y: controller.leftThumbstick.yAxis.value)
    }

    static func addingStickDirections(to buttons: UInt16, x: Float, y: Float) -> UInt16 {
        var result = buttons
        if y > 0.4 { result |= RetroButton.up.mask }
        if y < -0.4 { result |= RetroButton.down.mask }
        if x < -0.4 { result |= RetroButton.left.mask }
        if x > 0.4 { result |= RetroButton.right.mask }
        return result
    }

    public static func stackedTouch(x: Double, y: Double, horizontalScale: Double = 1) -> (x: Int16, y: Int16)? {
        guard x.isFinite, y.isFinite, (0...1).contains(horizontalScale) else { return nil }
        let x = min(1, max(0, x))
        let y = min(1, max(0, y))
        // The stylus occupies the lower half of the stacked libretro frame.
        return (Int16((x * 2 - 1) * 32764 * horizontalScale), Int16(50 + y * 32714))
    }
}

extension RetroMedia {
    public static func buttons(from controller: GCExtendedGamepad?) -> UInt16 {
        ControllerInputMapper.buttons(from: controller)
    }
}

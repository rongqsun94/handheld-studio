import AppKit
import Combine
import GameController
import RetroBridge
import ROMCatalog
import StudioCoreSupport

/// Collects Mac input on the main actor before a frame is scheduled on the core worker.
@MainActor
final class MacInputRouter: ObservableObject {
    struct KeyboardContext {
        let secondPlayer: Bool
        let speedCommands: Bool
        let microphone: Bool
    }

    enum KeyboardAction: Equatable {
        case controlsChanged
        case microphone(pressed: Bool)
    }

    struct Snapshot: Sendable {
        let primary: EmulationInput
        let secondButtons: UInt16?
        let analog: Analog?
        let motion: RB3DSMotion?
        let fastForwardHeld: Bool
        let rewindHeld: Bool
        let controllerMicrophoneHeld: Bool
        let acceptsMicrophoneInput: Bool
    }

    struct Analog: Sendable {
        let leftX: Int16
        let leftY: Int16
        let rightX: Int16
        let rightY: Int16

        func apply(to core: OpaquePointer) {
            rb_set_analog(core, leftX, leftY, rightX, rightY)
        }
    }

    @Published private(set) var aim = CGPoint.zero
    @Published private(set) var inverted = false
    var isSuspended = false
    private(set) var keyboardRewindHeld = false

    private var keyboardFastForwardHeld = false
    private var keys: Set<UInt16> = []
    private var touchX: Int16 = 0
    private var touchY: Int16 = 0
    private var touchDown = false
    private var motion: RB3DSMotion?
    private var keyboardMonitor: Any?

    private static let primaryKeys: [UInt16: RetroButton] = [
        6: .b, 1: .y, 60: .select, 36: .start,
        126: .up, 125: .down, 123: .left, 124: .right,
        7: .a, 0: .x, 12: .l, 13: .r,
    ]
    private static let secondPlayerKeys: [UInt16: RetroButton] = [
        3: .b, 19: .select, 18: .start, 34: .up, 40: .down, 38: .left, 37: .right, 5: .a, 15: .l, 17: .r,
    ]

    func installKeyboardMonitor(context: @escaping @MainActor () -> KeyboardContext?,
                                perform: @escaping @MainActor (KeyboardAction) -> Void) {
        removeKeyboardMonitor()
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, !self.isSuspended, !event.modifierFlags.contains(.command),
                      !(event.window?.firstResponder is NSTextView), let context = context() else { return false }
                let pressed = event.type == .flagsChanged ? event.modifierFlags.contains(.shift) : event.type == .keyDown
                guard let action = self.handleKey(event.keyCode, pressed: pressed, context: context) else { return false }
                perform(action)
                return true
            }
            return consumed ? nil : event
        }
    }

    func removeKeyboardMonitor() {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
    }

    func handleKey(_ key: UInt16, pressed: Bool, context: KeyboardContext) -> KeyboardAction? {
        guard !isSuspended else { return nil }
        switch key {
        case 48 where context.speedCommands: keyboardFastForwardHeld = pressed
        case 51 where context.speedCommands: keyboardRewindHeld = pressed
        case 46 where context.microphone: return .microphone(pressed: pressed)
        default:
            guard Self.primaryKeys[key] != nil || (context.secondPlayer && Self.secondPlayerKeys[key] != nil) else { return nil }
            if pressed { keys.insert(key) }
            else { keys.remove(key) }
        }
        return .controlsChanged
    }

    func setTouch(_ point: CGPoint?, size: CGSize, platform: ROMPlatform?, frameWidth: Int, frameHeight: Int) {
        guard platform == .nds || platform == .threeDS, let point, size.width > 0, size.height > 0 else {
            releaseTouch()
            return
        }
        let scale = max(1, frameHeight / 480)
        let horizontalScale = platform == .threeDS ? Double(320 * scale) / Double(max(400 * scale, frameWidth)) : 1
        guard let touch = ControllerInputMapper.stackedTouch(x: Double(point.x / size.width),
                                                             y: Double(point.y / size.height),
                                                             horizontalScale: horizontalScale) else {
            releaseTouch()
            return
        }
        touchX = touch.x
        touchY = touch.y
        touchDown = true
    }

    func releaseTouch() {
        touchDown = false
    }

    func releaseGameButtons() {
        keys.removeAll()
        releaseTouch()
    }

    func releaseControls() {
        releaseGameButtons()
        keyboardFastForwardHeld = false
        keyboardRewindHeld = false
    }

    func resetSession() {
        releaseControls()
        isSuspended = false
        aim = .zero
        inverted = false
        motion = nil
    }

    func setAim(_ position: CGPoint) -> RB3DSMotion? {
        guard position.x.isFinite, position.y.isFinite else { return nil }
        let clamped = CGPoint(x: max(-1, min(1, position.x)), y: max(-1, min(1, position.y)))
        guard clamped != aim else { return nil }
        aim = clamped
        return updateMotion()
    }

    func setInverted(_ value: Bool) -> RB3DSMotion? {
        guard value != inverted else { return nil }
        inverted = value
        return updateMotion()
    }

    func snapshot(platform: ROMPlatform?, secondPlayer: Bool, dsLinkRole: Int?,
                  overriding input: EmulationInput? = nil) -> Snapshot {
        let appActive = NSApp?.isActive == true
        let controllers = activeControllers(dsLinkRole: dsLinkRole, appActive: appActive)
        let controller = controllers.first
        let primary = input ?? EmulationInput(buttons: buttons(from: controller, mapping: Self.primaryKeys),
                                              touchX: touchX, touchY: touchY, touchDown: touchDown)
        let second = secondPlayer ? buttons(from: controllers.dropFirst().first, mapping: Self.secondPlayerKeys) : nil
        return Snapshot(primary: primary, secondButtons: second,
                        analog: platform == .threeDS ? analog(from: controller, buttons: primary.buttons) : nil,
                        motion: motion,
                        fastForwardHeld: keyboardFastForwardHeld || controller?.rightTrigger.isPressed == true,
                        rewindHeld: keyboardRewindHeld || controller?.leftTrigger.isPressed == true,
                        controllerMicrophoneHeld: controller?.leftThumbstickButton?.isPressed == true,
                        acceptsMicrophoneInput: appActive && !isSuspended)
    }

    private func activeControllers(dsLinkRole: Int?, appActive: Bool) -> [GCExtendedGamepad] {
        guard !isSuspended else { return [] }
        let controllers = GCController.controllers().compactMap(\.extendedGamepad)
        guard let dsLinkRole else { return controllers }
        if controllers.count >= 2, (1...2).contains(dsLinkRole) { return [controllers[dsLinkRole - 1]] }
        return appActive ? controllers : []
    }

    private func buttons(from controller: GCExtendedGamepad?, mapping: [UInt16: RetroButton]) -> UInt16 {
        ControllerInputMapper.buttons(from: controller) | ControllerInputMapper.buttons(for: keys, mapping: mapping)
    }

    private func analog(from controller: GCExtendedGamepad?, buttons: UInt16) -> Analog {
        let left = controller?.leftThumbstick
        let right = controller?.rightThumbstick
        let leftX = left?.xAxis.value ?? 0
        let leftY = -(left?.yAxis.value ?? 0)
        func direction(_ button: RetroButton) -> Float { buttons & button.mask == 0 ? 0 : 1 }
        func axis(_ value: Float) -> Int16 { Int16(min(1, max(-1, value)) * 32767) }
        return Analog(leftX: axis(abs(leftX) > 0.12 ? leftX : direction(.right) - direction(.left)),
                      leftY: axis(abs(leftY) > 0.12 ? leftY : direction(.down) - direction(.up)),
                      rightX: axis(right?.xAxis.value ?? 0), rightY: axis(-(right?.yAxis.value ?? 0)))
    }

    private func updateMotion() -> RB3DSMotion {
        let x = Double(aim.x)
        let y = Double(aim.y)
        let upright = inverted ? -1.0 : 1.0
        let gravity = 9.80665
        let roll = x * Double.pi / 6
        let pitch = y * Double.pi / 6
        let sample = RB3DSMotion(
            accelerationX: Float(upright * gravity * sin(roll) * cos(pitch)),
            accelerationY: Float(-upright * gravity * cos(roll) * cos(pitch)),
            accelerationZ: Float(gravity * sin(pitch)),
            angularX: Float(-2.4 * y), angularY: Float(2.4 * x), angularZ: 0
        )
        motion = sample
        return sample
    }
}

import CoreGraphics
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@MainActor
struct MacInputRouterTests {
    @Test
    func routesKeyboardCommandsAndFreezesSeparatePlayerInputs() {
        let router = MacInputRouter()
        let solo = MacInputRouter.KeyboardContext(secondPlayer: false, speedCommands: false, microphone: false)
        #expect(router.handleKey(3, pressed: true, context: solo) == nil)
        #expect(router.handleKey(46, pressed: true, context: solo) == nil)
        #expect(router.handleKey(48, pressed: true, context: solo) == nil)
        #expect(router.handleKey(51, pressed: true, context: solo) == nil)
        #expect(router.handleKey(7, pressed: true, context: solo) == .controlsChanged)
        #expect(router.snapshot(platform: .gb, secondPlayer: false, dsLinkRole: nil).secondButtons == nil)

        let multiplayer = MacInputRouter.KeyboardContext(secondPlayer: true, speedCommands: false, microphone: false)
        #expect(router.handleKey(3, pressed: true, context: multiplayer) == .controlsChanged)
        let linked = router.snapshot(platform: .gb, secondPlayer: true, dsLinkRole: nil)
        #expect(linked.primary.buttons & RetroButton.a.mask != 0)
        #expect((linked.secondButtons ?? 0) & RetroButton.b.mask != 0)
        #expect(linked.analog == nil)

        let live = MacInputRouter.KeyboardContext(secondPlayer: false, speedCommands: true, microphone: true)
        #expect(router.handleKey(46, pressed: true, context: live) == .microphone(pressed: true))
        #expect(router.handleKey(46, pressed: false, context: live) == .microphone(pressed: false))
        #expect(router.handleKey(48, pressed: true, context: live) == .controlsChanged)
        #expect(router.handleKey(51, pressed: true, context: live) == .controlsChanged)
        router.releaseGameButtons()
        let paused = router.snapshot(platform: .nds, secondPlayer: false, dsLinkRole: nil)
        #expect(paused.fastForwardHeld && paused.rewindHeld)
        #expect(router.keyboardRewindHeld)

        router.isSuspended = true
        router.releaseControls()
        #expect(router.handleKey(7, pressed: true, context: live) == nil)
        let suspended = router.snapshot(platform: .gb, secondPlayer: true, dsLinkRole: nil)
        #expect(suspended.primary.buttons == 0 && suspended.secondButtons == 0)
        #expect(!suspended.fastForwardHeld && !suspended.rewindHeld && !suspended.acceptsMicrophoneInput)
        #expect(linked.primary.buttons & RetroButton.a.mask != 0)
        #expect((linked.secondButtons ?? 0) & RetroButton.b.mask != 0)
    }

    @Test
    func keepsTouchAndMotionWithTheAcceptedFrameAndHonorsExplicitInput() throws {
        let router = MacInputRouter()
        let size = CGSize(width: 320, height: 240)
        router.setTouch(CGPoint(x: 320, y: 240), size: size, platform: .threeDS, frameWidth: 800, frameHeight: 480)
        let aimed = try #require(router.setAim(CGPoint(x: 2, y: -2)))
        #expect(router.aim == CGPoint(x: 1, y: -1))
        let accepted = router.snapshot(platform: .threeDS, secondPlayer: false, dsLinkRole: nil)
        #expect(accepted.primary.touchDown && accepted.primary.touchX == 13105 && accepted.primary.touchY == 32764)
        #expect(accepted.motion?.accelerationY == aimed.accelerationY)

        let inverted = try #require(router.setInverted(true))
        #expect(inverted.accelerationY == -aimed.accelerationY)
        #expect(inverted.accelerationZ == aimed.accelerationZ)
        router.releaseTouch()
        router.isSuspended = true
        let explicit = EmulationInput(buttons: RetroButton.right.mask | RetroButton.up.mask, touchX: -30, touchY: 70, touchDown: true)
        let stepped = router.snapshot(platform: .threeDS, secondPlayer: false, dsLinkRole: nil, overriding: explicit)
        #expect(stepped.primary.buttons == explicit.buttons)
        #expect(stepped.primary.touchDown && stepped.primary.touchX == -30 && stepped.primary.touchY == 70)
        #expect(stepped.analog?.leftX == 32767 && stepped.analog?.leftY == -32767)
        #expect(stepped.motion?.accelerationY == inverted.accelerationY)
        #expect(accepted.primary.touchDown && accepted.motion?.accelerationY == aimed.accelerationY)

        router.resetSession()
        let reopened = router.snapshot(platform: .nds, secondPlayer: false, dsLinkRole: nil)
        #expect(router.aim == .zero && !router.inverted && !router.isSuspended)
        #expect(!reopened.primary.touchDown && reopened.motion == nil)
    }
}

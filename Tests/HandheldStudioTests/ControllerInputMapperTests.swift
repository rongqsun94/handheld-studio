import Testing
@testable import StudioCoreSupport

@Suite
struct ControllerInputMapperTests {
    @Test
    func combinesHeldKeysAndTheirAliasesUsingTheSelectedBindings() {
        let primary: [UInt16: RetroButton] = [36: .start, 76: .start, 126: .up, 7: .a]
        let secondary: [UInt16: RetroButton] = [18: .start, 34: .up, 5: .a]
        let held: Set<UInt16> = [36, 76, 126, 5, 7, 99]
        #expect(ControllerInputMapper.buttons(for: held, mapping: primary) == 0x118)
        #expect(ControllerInputMapper.buttons(for: held, mapping: secondary) == 0x100)
        #expect(ControllerInputMapper.buttons(for: [99], mapping: primary) == 0)
    }

    @Test
    func addsStickDirectionsBeyondTheThresholdWithoutLosingDigitalButtons() {
        let digital = RetroButton.up.mask | RetroButton.b.mask
        #expect(ControllerInputMapper.buttons(from: nil) == 0)
        #expect(ControllerInputMapper.addingStickDirections(to: digital, x: 0.4, y: -0.4) == digital)
        #expect(ControllerInputMapper.addingStickDirections(to: digital, x: -0.4, y: 0.4) == digital)
        #expect(ControllerInputMapper.addingStickDirections(to: digital, x: 0.41, y: -0.41) == 0xB1)
        #expect(ControllerInputMapper.addingStickDirections(to: 0, x: -0.41, y: 0.41) == 0x50)
    }

    @Test
    func quantizesTheStackedTouchScreenBounds() throws {
        let upperLeft = try #require(ControllerInputMapper.stackedTouch(x: -0.1, y: 0))
        #expect(upperLeft.x == -32764)
        #expect(upperLeft.y == 50)
        let center = try #require(ControllerInputMapper.stackedTouch(x: 0.5, y: 0.5))
        #expect(center.x == 0)
        #expect(center.y == 16407)
        let lowerRight = try #require(ControllerInputMapper.stackedTouch(x: 1, y: 1.1))
        #expect(lowerRight.x == 32764)
        #expect(lowerRight.y == 32764)
    }

    @Test
    func preservesTheNarrower3DSTouchAreaAndRejectsInvalidCoordinates() {
        #expect(ControllerInputMapper.stackedTouch(x: 1, y: 1, horizontalScale: 0.8)?.x == 26211)
        let wideRenderer = ControllerInputMapper.stackedTouch(x: 0, y: 1, horizontalScale: 0.4)
        #expect(wideRenderer?.x == -13105)
        #expect(wideRenderer?.y == 32764)
        #expect(ControllerInputMapper.stackedTouch(x: .nan, y: 0)?.x == nil)
        #expect(ControllerInputMapper.stackedTouch(x: 0, y: .infinity)?.x == nil)
        #expect(ControllerInputMapper.stackedTouch(x: 1, y: 1, horizontalScale: 2)?.x == nil)
    }
}

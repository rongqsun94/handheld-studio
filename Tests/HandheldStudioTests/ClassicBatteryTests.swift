import Foundation
import Testing
@testable import HandheldStudio

struct ClassicBatteryTests {
    @Test func sameSizeRequiresNonemptyDataAndPreservesEveryByte() {
        let bytes = Data([0, 45, 255])
        for platform: Platform in [.gb, .gbc, .gba, .ds] {
            #expect(ClassicBattery.normalize(bytes, platform: platform, expectedSize: bytes.count) == bytes)
            #expect(ClassicBattery.normalize(Data(), platform: platform, expectedSize: 0) == nil)
            #expect(ClassicBattery.normalize(bytes, platform: platform, expectedSize: 0) == nil)
        }
    }

    @Test(arguments: [512, 8192, 32768, 65536])
    func gbaLinkUsesErasedPaddingAndTrimsOnlyThatPadding(nativeSize: Int) throws {
        var native = Data(repeating: 0xa5, count: nativeSize)
        native[nativeSize - 1] = 0x19
        let linkSize = ClassicBattery.gbaLinkSize
        let expanded = try #require(ClassicBattery.normalize(native, platform: .gba, expectedSize: linkSize))
        #expect(expanded.count == linkSize)
        #expect(expanded.prefix(nativeSize) == native)
        #expect(expanded.dropFirst(nativeSize).allSatisfy { $0 == 0xff })
        #expect(ClassicBattery.normalize(expanded, platform: .gba, expectedSize: nativeSize) == native)

        var largerSave = expanded
        largerSave[nativeSize] = 0x5a
        #expect(ClassicBattery.normalize(largerSave, platform: .gba, expectedSize: nativeSize) == nil)
    }

    @Test func resizingRejectsOtherPlatformsAndUnknownOrUnequalNativeSizes() {
        let small = Data(repeating: 0xff, count: 8192)
        let linkSize = ClassicBattery.gbaLinkSize
        for platform: Platform in [.gb, .gbc, .ds] {
            #expect(ClassicBattery.normalize(small, platform: platform, expectedSize: linkSize) == nil)
        }
        #expect(ClassicBattery.normalize(small, platform: .gba, expectedSize: 32768) == nil)
        #expect(ClassicBattery.normalize(Data([1, 2]), platform: .gba, expectedSize: linkSize) == nil)
        let link = Data(repeating: 0xff, count: linkSize)
        #expect(ClassicBattery.normalize(link, platform: .gba, expectedSize: 16384) == nil)
        #expect(ClassicBattery.isNativeGBALength(linkSize))
        #expect(!ClassicBattery.isNativeGBALength(16384))
    }

    @Test func suppliesOnlyFlashToTheCoreAndKeepsTheDesktopClockForExport() throws {
        let flash = Data(repeating: 0x6d, count: ClassicBattery.gbaLinkSize)
        let clock = Data(0..<16)
        let save = flash + clock
        let payload = try #require(ClassicBattery.payload(save, isGameBoyAdvance: true, expectedSize: flash.count))
        #expect(payload.memory == flash)
        #expect(payload.gbaClock == clock)
        let native = try #require(ClassicBattery.payload(flash, isGameBoyAdvance: true, expectedSize: flash.count))
        #expect(native.memory == flash)
        #expect(native.gbaClock == nil)
        #expect(ClassicBattery.normalize(save, platform: .gba, expectedSize: flash.count) == flash)
        #expect(ClassicBattery.normalize(save, platform: .gbc, expectedSize: flash.count) == nil)
        #expect(ClassicBattery.normalize(save, platform: .gba, expectedSize: flash.count / 2) == nil)
        #expect(ClassicBattery.normalize(save + Data([0]), platform: .gba, expectedSize: flash.count) == nil)
        #expect(ClassicBattery.gbaSave(flash, clock: ClassicBattery.gbaClock(in: save)) == save)
    }
}

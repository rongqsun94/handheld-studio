import Foundation
import StudioCoreSupport

typealias ClassicBattery = StudioCoreSupport.ClassicBattery

extension ClassicBattery {
    static func normalize(_ bytes: Data, platform: Platform, expectedSize: Int) -> Data? {
        normalize(bytes, isGameBoyAdvance: platform == .gba, expectedSize: expectedSize)
    }
}

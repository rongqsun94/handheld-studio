import Foundation

public enum ClassicBattery {
    public static let gbaLinkSize = 128 * 1024
    public static let gbaClockSize = 16
    public static let gbaClockedSize = gbaLinkSize + gbaClockSize

    public static func gbaClock(in bytes: Data) -> Data? {
        guard bytes.count == gbaClockedSize else { return nil }
        return Data(bytes.suffix(gbaClockSize))
    }

    public static func gbaSave(_ payload: Data, clock: Data?) -> Data {
        guard payload.count == gbaLinkSize, let clock else { return payload }
        return payload + clock
    }

    public static func isNativeGBALength(_ length: Int) -> Bool {
        switch length {
        case 512, 8 * 1024, 32 * 1024, 64 * 1024, gbaLinkSize: true
        default: false
        }
    }

    public static func normalize(_ bytes: Data, isGameBoyAdvance: Bool, expectedSize: Int) -> Data? {
        guard expectedSize > 0, !bytes.isEmpty else { return nil }
        if bytes.count == expectedSize { return bytes }
        if isGameBoyAdvance, expectedSize == gbaLinkSize, bytes.count == gbaClockedSize {
            return Data(bytes.prefix(gbaLinkSize))
        }
        guard isGameBoyAdvance, isNativeGBALength(bytes.count), isNativeGBALength(expectedSize) else { return nil }

        if expectedSize == gbaLinkSize {
            var expanded = bytes
            expanded.append(Data(repeating: 0xff, count: expectedSize - bytes.count))
            return expanded
        }
        // The split-screen core allocates erased Flash-sized buffers even for smaller cartridges.
        guard bytes.count == gbaLinkSize, bytes.dropFirst(expectedSize).allSatisfy({ $0 == 0xff }) else { return nil }
        return Data(bytes.prefix(expectedSize))
    }
}

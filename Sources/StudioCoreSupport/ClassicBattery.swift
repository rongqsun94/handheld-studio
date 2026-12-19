import Foundation

public enum ClassicBattery {
    public static let gbaLinkSize = 128 * 1024
    public static let gbaClockSize = 16
    public static let gbaClockedSize = gbaLinkSize + gbaClockSize

    public struct Payload: Sendable {
        public let memory: Data
        /// The core determines whether the optional desktop trailer contains a usable RTC.
        public let gbaClock: Data?
    }

    public static func payload(_ bytes: Data, isGameBoyAdvance: Bool, expectedSize: Int) -> Payload? {
        guard let memory = normalize(bytes, isGameBoyAdvance: isGameBoyAdvance, expectedSize: expectedSize) else {
            return nil
        }
        return Payload(memory: memory, gbaClock: isGameBoyAdvance ? gbaClock(in: bytes) : nil)
    }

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

    static func acceptsLength(_ length: Int, isGameBoyAdvance: Bool, expectedSize: Int) -> Bool {
        guard length > 0, expectedSize > 0 else { return false }
        if length == expectedSize { return true }
        guard isGameBoyAdvance, isNativeGBALength(expectedSize) else { return false }
        if expectedSize == gbaLinkSize {
            return isNativeGBALength(length) || length == gbaClockedSize
        }
        return length == gbaLinkSize
    }

    public static func normalize(_ bytes: Data, isGameBoyAdvance: Bool, expectedSize: Int) -> Data? {
        guard acceptsLength(bytes.count, isGameBoyAdvance: isGameBoyAdvance, expectedSize: expectedSize) else { return nil }
        if bytes.count == expectedSize { return bytes }
        if expectedSize == gbaLinkSize {
            if bytes.count == gbaClockedSize { return Data(bytes.prefix(gbaLinkSize)) }
            var expanded = bytes
            expanded.append(Data(repeating: 0xff, count: expectedSize - bytes.count))
            return expanded
        }
        // The split-screen core allocates erased Flash-sized buffers even for smaller cartridges.
        guard bytes.dropFirst(expectedSize).allSatisfy({ $0 == 0xff }) else { return nil }
        return Data(bytes.prefix(expectedSize))
    }
}

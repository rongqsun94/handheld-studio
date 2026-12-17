import Darwin
import Foundation

enum ClassicRTC {
    enum Format: Equatable {
        case mgba, sameBoy

        var byteCount: Int { self == .mgba ? 48 : 32 }
    }

    // SameBoy's MBC3 battery reader also rejects timestamps before 1997.
    private static let minimumTimestamp: UInt64 = 852_076_800
    static let mbc3FooterSizes = [44, Format.mgba.byteCount]

    static func containsMBC3Timer(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let descriptor = open(url.resolvingSymlinksInPath().path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { _ = close(descriptor) }

        var info = stat()
        var cartridgeType: UInt8 = 0
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              pread(descriptor, &cartridgeType, 1, 0x147) == 1 else { return false }
        return cartridgeType == 0x0f || cartridgeType == 0x10
    }

    static func emptyMGBA(now: Date = .now) -> Data {
        let empty = Registers(seconds: 0, minutes: 0, hours: 0, days: 0, control: 0)
        return encode(real: empty, latched: empty, timestamp: unixTimestamp(now) ?? minimumTimestamp, as: .mgba)
    }

    static func importMBC3Footer(_ footer: Data, now: Date = .now) -> Data? {
        guard mbc3FooterSizes.contains(footer.count) else { return nil }
        var native = footer
        if footer.count == 44 { native.append(contentsOf: [0, 0, 0, 0]) }
        let input = Array(native)
        let savedAt = littleEndian(input[40..<48])
        // BGB and older VBA use this marker when a device has no Unix clock.
        let noHostTime = savedAt == 0x7fff_ffff_7fff_ffff || (footer.count == 44 && savedAt == 0x7fff_ffff)
        guard noHostTime || convert(native, from: .mgba, to: .mgba, now: now) != nil else { return nil }
        // The legacy 32-bit format stores the live registers at the save time.
        // Desktop mGBA's 64-bit format timestamps the most recent latch.
        if !noHostTime, footer.count == Format.mgba.byteCount { return native }
        let fields = stride(from: 0, to: 20, by: 4).map { index in
            littleEndian(input[index..<(index + 4)])
        }
        guard let timestamp = noHostTime ? unixTimestamp(now) : savedAt,
              let live = Registers.decode(fields[...]) else { return nil }
        return encode(real: live, latched: live, timestamp: timestamp, as: .mgba)
    }

    static func exportMBC3Footer(_ native: Data, now: Date = .now) -> Data? {
        guard let timestamp = unixTimestamp(now),
              let clock = convert(native, from: .mgba, to: .sameBoy, now: now),
              let live = Registers.decode(clock.prefix(5).map(UInt64.init)[...]) else { return nil }
        // Both register groups use the same timestamp so desktop mGBA and readers
        // that start from the running registers continue the clock at the same time.
        return encode(real: live, latched: live, timestamp: timestamp, as: .mgba)
    }

    static func convert(_ bytes: Data, from source: Format, to target: Format, now: Date = .now) -> Data? {
        guard bytes.count == source.byteCount, let now = unixTimestamp(now) else { return nil }
        let input = Array(bytes)
        let offset = source == .mgba ? 40 : 16
        let timestamp = littleEndian(input[offset..<(offset + 8)])
        guard timestamp >= minimumTimestamp, timestamp <= now else { return nil }

        let real: Registers
        let latched: Registers
        switch source {
        case .mgba:
            let words = stride(from: 0, to: 40, by: 4).map { index in
                littleEndian(input[index..<(index + 4)])
            }
            guard let current = Registers.decode(words.prefix(5)),
                  let previous = Registers.decode(words.suffix(5)) else { return nil }
            real = current
            latched = previous
        case .sameBoy:
            let registers = input.prefix(10).map(UInt64.init)
            let cycles = littleEndian(input[24..<28])
            guard cycles < 8_388_608,
                  let current = Registers.decode(registers.prefix(5)),
                  let previous = Registers.decode(registers.suffix(5)) else { return nil }
            real = current
            latched = previous
        }
        if source == target { return bytes }

        // mGBA's save timestamp belongs to the latched registers. Its first group is a
        // computed view at a later point and is ignored when loading a battery.
        let elapsed = now - timestamp
        let live = (source == .mgba ? latched : real).advanced(by: elapsed)
        // mGBA loads a single register group. Seed it from the live clock so a stale
        // SameBoy latch does not reset the time when the next game starts.
        return encode(real: live, latched: target == .mgba ? live : latched, timestamp: now, as: target)
    }

    private static func unixTimestamp(_ date: Date) -> UInt64? {
        let seconds = date.timeIntervalSince1970
        guard seconds >= Double(minimumTimestamp), seconds < Double(Int64.max) else { return nil }
        return UInt64(seconds)
    }

    private static func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }

    private static func encode(real: Registers, latched: Registers, timestamp: UInt64, as format: Format) -> Data {
        var result = Data()
        let registers = real.bytes + latched.bytes
        switch format {
        case .mgba:
            for register in registers {
                result.append(contentsOf: [register, 0, 0, 0])
            }
        case .sameBoy:
            result.append(contentsOf: registers)
            result.append(contentsOf: [UInt8](repeating: 0, count: 6))  // Alignment before SameBoy's timestamp.
        }
        for offset in stride(from: 0, to: 64, by: 8) {
            result.append(UInt8(truncatingIfNeeded: timestamp >> offset))
        }
        if format == .sameBoy {
            result.append(contentsOf: [UInt8](repeating: 0, count: 8))  // Cycle accumulator and unused MBC3 tail.
        }
        return result
    }

    private struct Registers {
        private static let secondsPerDay: UInt64 = 86_400

        let seconds: UInt8
        let minutes: UInt8
        let hours: UInt8
        let days: UInt8
        let control: UInt8

        var bytes: [UInt8] { [seconds, minutes, hours, days, control] }

        static func decode(_ values: ArraySlice<UInt64>) -> Self? {
            let fields = Array(values)
            guard fields.count == 5, fields[0] < 60, fields[1] < 60, fields[2] < 24,
                  fields[3] <= UInt8.max, fields[4] & ~UInt64(0xc1) == 0 else { return nil }
            return Self(seconds: UInt8(fields[0]), minutes: UInt8(fields[1]), hours: UInt8(fields[2]),
                        days: UInt8(fields[3]), control: UInt8(fields[4]))
        }

        func advanced(by elapsed: UInt64) -> Self {
            guard elapsed > 0, control & 0x40 == 0 else { return self }
            let day = UInt64(days) | (UInt64(control & 1) << 8)
            let local = UInt64(hours) * 3_600 + UInt64(minutes) * 60 + UInt64(seconds)
            let cycle = 512 * Self.secondsPerDay
            let advanced = day * Self.secondsPerDay + local + elapsed % cycle
            let wrapped = advanced % cycle
            let nextDay = wrapped / Self.secondsPerDay
            let carry: UInt8 = elapsed >= cycle || advanced >= cycle ? 0x80 : 0
            let flags = (control & 0xc0) | carry | UInt8(nextDay >> 8)
            return Self(seconds: UInt8(wrapped % 60), minutes: UInt8(wrapped / 60 % 60),
                        hours: UInt8(wrapped / 3_600 % 24), days: UInt8(truncatingIfNeeded: nextDay), control: flags)
        }
    }
}
